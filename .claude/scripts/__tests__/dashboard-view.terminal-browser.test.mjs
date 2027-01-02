// SPDX-License-Identifier: Apache-2.0
// jsdom + fake WebSocket tests for /terminal desktop live Virtual Browser viewer and Snap & Annotate.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { JSDOM } from 'jsdom';

import { cssAt, read, settle } from './dashboard-view.helpers.mjs';
import { bootTerminalPage, installFakeTimers, makePacket, setViewportWidth } from './dashboard-view.terminal-helpers.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));

function jsonResponse(body, status = 200) {
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: { get: () => '' },
    json: async () => body,
    text: async () => JSON.stringify(body),
  };
}

function makeSession(overrides = {}) {
  return {
    id: 'ct-111122223333',
    kind: 'foreman',
    cli: 'claude',
    repo: 'acme-app',
    label: 'Fast lane',
    owner: 'max',
    dead: false,
    attached: 0,
    attachedCount: 0,
    chatSupported: true,
    browserUrl: 'http://127.0.0.1:20104',
    ...overrides,
  };
}

function makeDefaultFetch(sessions, uploads = []) {
  return async (target, opts) => {
    const url = String(target);
    if (url === '/api/terms' || url.startsWith('/api/terms?')) {
      return jsonResponse({
        mode: 'local', enrolled: true, unlocked: true, sessions, targets: [],
        foremen: [], researchClis: {}, researchModels: {}, researchSetup: {}, models: {}, efforts: {},
      });
    }
    if (url === '/api/terms/ticket') {
      return jsonResponse({ ticket: 'tok123456', sessionId: sessions[0]?.id || 'ct-111122223333', expiresIn: 15 });
    }
    if (url.endsWith('/upload')) {
      uploads.push({ url, headers: opts.headers || {}, body: opts.body });
      return jsonResponse({ path: '/tmp/conveyor-term-uploads/ct-111122223333/snap.png', name: 'snap.png', bytes: 128 });
    }
    if (url.includes('/chat')) {
      return jsonResponse({ events: [], cursor: '0', hasMore: false, state: 'idle' });
    }
    if (url.includes('/frame-check')) {
      throw new Error(`frame-check must never be called for browser URLs: ${url}`);
    }
    return jsonResponse({});
  };
}

function findBrowserWs(sockets) {
  return sockets.find((ws) => String(ws.url).includes('/browser')) || null;
}

function openFakeWs(ws) {
  ws.open();
}

function sendWsJson(ws, obj) {
  ws.receive(JSON.stringify(obj));
}

function patchWsOwner(w, sockets) {
  return sockets;
}

function installCanvas2dStub(w, drawOps) {
  const origGetContext = w.HTMLCanvasElement.prototype.getContext;
  const origToBlob = w.HTMLCanvasElement.prototype.toBlob;
  w.HTMLCanvasElement.prototype.getContext = function getContext(kind) {
    if (kind !== '2d') return origGetContext ? origGetContext.call(this, kind) : null;
    return {
      save() {}, restore() {}, beginPath() {}, closePath() {}, fill() {}, stroke() {},
      drawImage() { drawOps.push({ op: 'drawImage' }); },
      fillRect(x, y, bw, bh) { drawOps.push({ op: 'fillRect', x, y, bw, bh }); },
      strokeRect(x, y, bw, bh) { drawOps.push({ op: 'strokeRect', x, y, bw, bh }); },
      moveTo(x, y) { drawOps.push({ op: 'moveTo', x, y }); },
      lineTo(x, y) { drawOps.push({ op: 'lineTo', x, y }); },
      arc(cx, cy, r) { drawOps.push({ op: 'arc', cx, cy, r }); },
      fillText(text, x, y) { drawOps.push({ op: 'fillText', text, x, y }); },
    };
  };
  w.HTMLCanvasElement.prototype.toBlob = function toBlob(cb, mime) {
    const pngSig = new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13]);
    cb(new w.Blob([pngSig], { type: mime || 'image/png' }));
  };
  return () => {
    w.HTMLCanvasElement.prototype.getContext = origGetContext;
    w.HTMLCanvasElement.prototype.toBlob = origToBlob;
  };
}

test('desktop side-by-side dock, 660px/split full-pane fallback, tab hide pause, and host-* hiding', async () => {
  // Bug: browser dock stealing focus, failing to pause stream on hide/tab switch, staying side-by-side at 660px/split, or showing on host-* sessions.
  const local = makeSession();
  const second = makeSession({ id: 'ct-222233334444', label: 'Second tab', browserUrl: 'http://127.0.0.1:20105' });
  const remote = makeSession({ id: 'host-999900001111', kind: 'shell-host', label: 'Build host shell', chatSupported: false });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeDefaultFetch([local, second, remote]),
    setup: (w) => patchWsOwner(w, []),
  });
  try {
    const { w, doc, sockets } = page;
    const item = doc.querySelector(`.sitem[data-session-id="${local.id}"]`);
    item.click();
    await settle();
    await settle();

    // Idle viewer WS connects automatically on initEntry for polite auto-open without streaming.
    const bws = findBrowserWs(sockets);
    assert.ok(bws, 'expected idle /ws/term/<id>/browser WebSocket from initEntry');
    assert.deepEqual(Array.from(bws.protocols), ['conveyor-browser-v1', 'conveyor-ticket-tok123456']);
    openFakeWs(bws);
    await settle();
    assert.equal(bws.sent.some((s) => JSON.parse(s).type === 'stream' && JSON.parse(s).active === true), false);

    const btnBrowser = doc.getElementById('btn-browser');
    assert.equal(btnBrowser.hidden, false);
    assert.equal(btnBrowser.disabled, false);

    // Opening browser dock does not steal focus from the active element.
    const focusBefore = doc.activeElement;
    btnBrowser.click();
    await settle();
    await settle();
    assert.equal(doc.activeElement, focusBefore);

    const pane = doc.querySelector(`.pane[data-session-id="${local.id}"]`);
    const browserEl = pane.querySelector('.pane-browser');
    assert.equal(pane.classList.contains('has-browser'), true);
    assert.equal(pane.classList.contains('browser-fullpane'), false);
    assert.equal(browserEl.hidden, false);
    assert.ok(bws.sent.some((s) => JSON.parse(s).type === 'stream' && JSON.parse(s).active === true));

    // E17: switching to another terminal tab pauses the hidden tab's screencast.
    bws.sent.length = 0;
    doc.querySelector(`.sitem[data-session-id="${second.id}"]`).click();
    await settle();
    await settle();
    assert.ok(bws.sent.some((s) => JSON.parse(s).type === 'stream' && JSON.parse(s).active === false));

    // Returning to the first tab resumes its screencast.
    bws.sent.length = 0;
    item.click();
    await settle();
    await settle();
    assert.ok(bws.sent.some((s) => JSON.parse(s).type === 'stream' && JSON.parse(s).active === true));

    // Narrow 660px switches to full-pane fallback with ← Terminal button.
    setViewportWidth(w, 660);
    w.dispatchEvent(new w.Event('resize'));
    await settle();
    assert.equal(pane.classList.contains('browser-fullpane'), true);
    const backBtn = browserEl.querySelector('button[aria-label="Back to the terminal"]');
    assert.ok(backBtn);

    // E5: Install browser menu item stays hidden on working sessions; browserMissing overlay has Dismiss.
    const menuBtn = browserEl.querySelector('button[aria-label="Browser menu"]');
    const menuInstall = Array.from(browserEl.querySelectorAll('.browser-menu-pop button')).find((b) => b.textContent === 'Install browser');
    assert.equal(menuInstall.hidden, true);
    sendWsJson(bws, { type: 'browserMissing', hint: 'Browser binary is not installed on this host.' });
    assert.equal(browserEl.querySelector('.browser-missing').hidden, false);
    assert.equal(menuInstall.hidden, false);
    const dismissBtn = Array.from(browserEl.querySelectorAll('.browser-missing button')).find((b) => b.textContent === 'Dismiss');
    assert.ok(dismissBtn);
    dismissBtn.click();
    assert.equal(browserEl.querySelector('.browser-missing').hidden, true);
    menuBtn.click();
    menuBtn.click();

    // Hide button pauses screencast immediately.
    bws.sent.length = 0;
    const hideBtn = browserEl.querySelector('button[aria-label="Hide the browser"]');
    hideBtn.click();
    await settle();
    assert.equal(browserEl.hidden, true);
    assert.ok(bws.sent.some((s) => JSON.parse(s).type === 'stream' && JSON.parse(s).active === false));

    // Remote host-* session enables the Browser button, shows SSH · LOCAL pill, and displays missing-engine banner.
    const remoteItem = doc.querySelector(`.sitem[data-session-id="${remote.id}"]`);
    remoteItem.click();
    await settle();
    await settle();
    assert.equal(btnBrowser.hidden, false);
    assert.equal(btnBrowser.disabled, false);
    btnBrowser.click();
    await settle();
    await settle();
    const remoteWs = sockets.find((ws) => String(ws.url).includes(`/ws/term/${remote.id}/browser`));
    assert.ok(remoteWs, 'expected remote browser WebSocket');
    assert.ok(String(remoteWs.url).includes('repo='), 'expected repo query param for remote pinned engine resolution');
    openFakeWs(remoteWs);
    await settle();
    sendWsJson(remoteWs, {
      type: 'tabs',
      activeTargetId: 'rt1',
      tabs: [{ targetId: 'rt1', title: 'Remote App', url: 'http://localhost:5173/', active: true }],
    });
    const remotePane = doc.querySelector(`.pane[data-session-id="${remote.id}"]`);
    const remotePill = remotePane.querySelector('.browser-url-form .browser-pill');
    assert.equal(remotePill.hidden, false);
    assert.equal(remotePill.textContent, 'SSH · LOCAL');
    sendWsJson(remoteWs, {
      type: 'browserMissing',
      reason: 'missing-engine',
      hint: 'Update the Conveyor engine on the remote build host.',
    });
    assert.equal(remotePane.querySelector('.browser-missing').hidden, false);
    assert.equal(remotePane.querySelector('.browser-missing strong').textContent, 'Remote browser unavailable');
    const remoteMenuInstall = Array.from(remotePane.querySelectorAll('.browser-menu-pop button')).find((b) => b.textContent === 'Install browser');
    assert.equal(remoteMenuInstall.hidden, true);
  } finally {
    page.close();
  }
});

test('focus/paste/copy/Esc isolation, Split click guard, reconnect guard, and F6 escape', async () => {
  // Bug: Cmd+V/Esc leaking into xterm, Cmd+C missing clipboard bridge, Split click or reconnect stealing focus off browser canvas.
  const local = makeSession();
  const second = makeSession({ id: 'ct-222233334444', label: 'Pane B', browserUrl: 'http://127.0.0.1:20105' });
  const copied = [];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeDefaultFetch([local, second]),
    setup: (w) => {
      Object.defineProperty(w.navigator, 'clipboard', {
        configurable: true,
        value: { writeText: async (text) => { copied.push(text); } },
      });
      return patchWsOwner(w, []);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector(`.sitem[data-session-id="${local.id}"]`).click();
    await settle();
    await settle();
    const termWs = sockets.find((ws) => !String(ws.url).includes('/browser'));
    if (termWs) openFakeWs(termWs);
    doc.getElementById('btn-browser').click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    openFakeWs(bws);
    await settle();

    const canvas = doc.querySelector('.browser-canvas');
    canvas.focus();
    assert.equal(doc.activeElement, canvas);
    assert.equal(w.DASH_TERM_UI.isBrowserTarget(canvas), true);
    assert.equal(w.DASH_TERM_UI.isEditableOutsidePanes({ els: { paneHost: doc.getElementById('pane-host') } }, canvas), true);

    // E12: Ctrl+V keydown inside browser must not leak into xterm or call adapter.paste.
    const pasteBefore = adapters[0] ? adapters[0].pasteCalls.length : 0;
    const cmdV = new w.KeyboardEvent('keydown', { key: 'v', ctrlKey: true, bubbles: true, cancelable: true });
    canvas.dispatchEvent(cmdV);
    assert.equal(adapters[0] ? adapters[0].pasteCalls.length : 0, pasteBefore);
    assert.equal(bws.sent.some((s) => JSON.parse(s).type === 'key' && JSON.parse(s).key === 'v'), false);

    // E9: Ctrl+C requests page selection and clipboard response writes to navigator.clipboard.
    const cmdC = new w.KeyboardEvent('keydown', { key: 'c', ctrlKey: true, bubbles: true, cancelable: true });
    canvas.dispatchEvent(cmdC);
    assert.ok(bws.sent.some((s) => JSON.parse(s).type === 'copy'));
    sendWsJson(bws, { type: 'clipboard', text: 'selected-text' });
    await settle();
    assert.deepEqual(copied, ['selected-text']);

    // Escape goes to the browser page over WS, never escaping to toolbar.
    const escEv = new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
    canvas.dispatchEvent(escEv);
    assert.ok(bws.sent.some((s) => {
      const m = JSON.parse(s);
      return m.type === 'key' && m.event === 'down' && m.key === 'Escape';
    }));

    // Paste event inside browser sends insertText to browser, never calling adapter.paste.
    const pasteEv = new w.Event('paste', { bubbles: true, cancelable: true });
    pasteEv.clipboardData = { getData: (t) => (t === 'text/plain' ? 'secret-token' : '') };
    canvas.dispatchEvent(pasteEv);
    assert.equal(adapters[0] ? adapters[0].pasteCalls.length : 0, pasteBefore);
    assert.ok(bws.sent.some((s) => {
      const m = JSON.parse(s);
      return m.type === 'insertText' && m.text === 'secret-token';
    }));

    // E12: Terminal WS reconnect must not call adapter.focusQuiet or steal focus off the canvas.
    // (makeFakeTermAdapter's focusQuiet only increments focusCalls without changing doc.activeElement.)
    assert.ok(termWs, 'expected terminal WebSocket for active session');
    const paneA = doc.querySelector(`.pane[data-session-id="${local.id}"]`);
    assert.ok(paneA, 'expected pane A for active session');
    const adapterA = adapters.find((a) => a.el === paneA.querySelector('.gcanvas'));
    assert.ok(adapterA, 'expected mounted terminal adapter for pane A');
    const focusBeforeReconnect = adapterA.focusCalls;
    termWs.open();
    await settle();
    assert.equal(adapterA.focusCalls, focusBeforeReconnect, 'terminal WS reconnect must not focus xterm while browser canvas is focused');
    assert.equal(doc.activeElement, canvas);

    // Split mode at 1280px must fall back to browser-fullpane, and E10 Split interactions inside
    // pane B's browser URL input must neither activate pane B nor call focusQuiet on either xterm.
    const splitBtn = doc.getElementById('btn-split');
    assert.ok(splitBtn && !splitBtn.hidden, 'expected #btn-split to be visible at 1280px');
    assert.equal(paneA.classList.contains('browser-fullpane'), false, 'single-pane 1280px browser dock should be side-by-side before Split');
    splitBtn.click();
    await settle();
    await settle();
    assert.equal(paneA.classList.contains('browser-fullpane'), true, 'Split mode at 1280px must fall back to browser-fullpane');
    assert.equal(paneA.querySelector('.pane-browser').classList.contains('is-fullpane'), true);
    const paneB = doc.querySelector(`.pane[data-session-id="${second.id}"]`);
    assert.ok(paneB, 'expected pane B in Split mode');
    const adapterB = adapters.find((a) => a.el === paneB.querySelector('.gcanvas'));
    assert.ok(adapterB, 'expected mounted terminal adapter for pane B');
    assert.equal(paneA.classList.contains('pane-focused'), true, 'pane A should remain active when entering Split');
    assert.equal(paneB.classList.contains('pane-focused'), false, 'pane B should not be active before interaction');
    const urlB = paneB.querySelector('.browser-url-input');
    assert.ok(urlB, 'expected pane B browser URL input');
    const focusABeforeSplitClick = adapterA.focusCalls;
    const focusBBeforeSplitClick = adapterB.focusCalls;
    urlB.dispatchEvent(new w.MouseEvent('pointerdown', { bubbles: true, cancelable: true }));
    urlB.dispatchEvent(new w.MouseEvent('click', { bubbles: true, cancelable: true }));
    urlB.dispatchEvent(new w.FocusEvent('focusin', { bubbles: true }));
    assert.equal(paneB.classList.contains('pane-focused'), false, 'interacting with pane B browser must not activate pane B');
    assert.equal(paneA.classList.contains('pane-focused'), true, 'pane A must stay active after pane B browser interaction');
    assert.equal(adapterB.focusCalls, focusBBeforeSplitClick, 'interacting with pane B browser must not focus pane B xterm');
    assert.equal(adapterA.focusCalls, focusABeforeSplitClick, 'interacting with pane B browser must not focus pane A xterm');
    assert.equal(doc.activeElement, canvas);

    // F6 leaves the browser dock to the toolbar.
    const f6Ev = new w.KeyboardEvent('keydown', { key: 'F6', bubbles: true, cancelable: true });
    canvas.dispatchEvent(f6Ev);
    assert.notEqual(doc.activeElement, canvas);
  } finally {
    page.close();
  }
});

test('OAuth popup tabs, JS dialog, 401 auth, native select picker, polite auto-open, cursor, and link routing', async () => {
  // Bug: popup close losing opener, native UI bridges missing, auto-open failing or stealing focus, agent cursor hidden, or /pulse/ hitting browser.
  const local = makeSession();
  let restoreCanvas;
  let fakeTimers = null;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeDefaultFetch([local]),
    setup: (w) => {
      fakeTimers = installFakeTimers(w);
      return patchWsOwner(w, []);
    },
  });
  try {
    const { w, doc, sockets, calls } = page;
    assert.equal(w.DASH_TERM_BROWSER.shouldRouteLinkToBrowser('http://localhost:5173/app', w.location.origin, local), true);
    assert.equal(w.DASH_TERM_BROWSER.shouldRouteLinkToBrowser('http://example.com', w.location.origin, local), true);
    assert.equal(w.DASH_TERM_BROWSER.shouldRouteLinkToBrowser(`${w.location.origin}/pulse`, w.location.origin, local), false);
    // E8: trailing slash on same-origin Board path must stay in page panel via normalizeBoardPath.
    assert.equal(w.DASH_TERM_BROWSER.shouldRouteLinkToBrowser(`${w.location.origin}/pulse/`, w.location.origin, local), false);
    assert.equal(w.DASH_TERM_BROWSER.shouldRouteLinkToBrowser(`${w.location.origin}/api/terms/${local.id}/file?path=a.js`, w.location.origin, local), false);

    // E2/E12: Real polite auto-open triggers once on agent navigate while closed without stealing focus.
    doc.querySelector(`.sitem[data-session-id="${local.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    assert.ok(bws, 'expected idle WS before opening dock');
    openFakeWs(bws);
    await settle();
    const focusBeforeAuto = doc.activeElement;
    sendWsJson(bws, { type: 'agentAction', action: 'navigate', url: 'http://localhost:5173/app' });
    fakeTimers.flush(2000);
    await settle();
    const pane = doc.querySelector(`.pane[data-session-id="${local.id}"]`);
    assert.equal(pane.classList.contains('has-browser'), true, 'polite auto-open should open dock on idle first navigation');
    assert.equal(doc.activeElement, focusBeforeAuto, 'polite auto-open must not steal focus');

    // A 1120px page shrunk to 560px used to receive a click halfway to the target.
    const canvas = pane.querySelector('.browser-canvas');
    canvas.getBoundingClientRect = canvas.parentElement.getBoundingClientRect =
      () => ({ left: 10, top: 20, width: 640, height: 400 });
    Object.assign(w, { ArrayBuffer, TextDecoder });
    restoreCanvas = installCanvas2dStub(w, []);
    w.createImageBitmap = async () => ({ width: 560, height: 400 });
    const center = { clientX: 330, clientY: 220 };
    for (const [seq, zoom, x, y] of [[1, 1, 280, 200], [2, 2, 140, 100], [3, undefined, 280, 200], [4, 0.5, 560, 400]]) {
      bws.receive(makePacket(seq, 560, 400, undefined, zoom));
      await settle();
      const start = bws.sent.length;
      for (const type of ['pointerdown', 'pointerup']) canvas.dispatchEvent(new w.MouseEvent(type, center));
      canvas.dispatchEvent(Object.assign(new w.Event('touchstart'), { touches: [center] }));
      canvas.dispatchEvent(Object.assign(new w.Event('touchend'), { touches: [], changedTouches: [center] }));
      const clicks = bws.sent.slice(start).map((s) => JSON.parse(s)).filter((m) => m.type === 'mouse');
      assert.deepEqual(clicks.map((m) => [m.event, m.x, m.y]), [
        ['down', x, y], ['up', x, y], ['down', x, y], ['up', x, y],
      ], `mouse and tap at page scale ${zoom}`);
    }

    // E3: Agent click coordinates display cursor and click ripple overlays.
    sendWsJson(bws, { type: 'agentAction', action: 'click', x: 320, y: 200 });
    assert.equal(doc.querySelector('.browser-agent-cursor').hidden, false);
    assert.equal(doc.querySelector('.browser-click-ripple').hidden, false);
    for (const el of pane.querySelectorAll('.browser-agent-cursor, .browser-click-ripple')) {
      assert.equal(el.style.left, '31.25%');
      assert.equal(el.style.top, '25%');
    }

    // OAuth popup tab renders and returns to opener when closed.
    sendWsJson(bws, {
      type: 'tabs',
      activeTargetId: 'popup-1',
      tabs: [
        { targetId: 'tab-1', title: 'Billing', url: 'http://localhost:5173/billing', active: false },
        { targetId: 'popup-1', title: 'OAuth Sign in', url: 'https://auth.example.com', openerId: 'tab-1', active: true },
      ],
    });
    assert.equal(doc.querySelectorAll('.browser-tab').length, 2);
    assert.equal(doc.querySelector('.browser-tab.active .browser-tab-title').textContent, 'OAuth Sign in');
    assert.equal(doc.querySelector('.browser-url-input').value, 'https://auth.example.com');
    const billingTabs = {
      type: 'tabs',
      activeTargetId: 'tab-1',
      tabs: [{ targetId: 'tab-1', title: 'Billing', url: 'http://localhost:5173/billing', active: true }],
    };
    sendWsJson(bws, billingTabs);
    assert.equal(doc.querySelector('.browser-tab.active .browser-tab-title').textContent, 'Billing');

    // A successful navigation cannot resolve a failed Clear browsing data request.
    const status = doc.querySelector('.browser-strip-info');
    const navigated = { ...billingTabs, navigatedTargetId: 'tab-1' };
    sendWsJson(bws, { type: 'error', message: 'clear failed' });
    sendWsJson(bws, navigated);
    assert.match(status.textContent, /clear failed/);
    assert.equal(status.hidden, false);
    sendWsJson(bws, { type: 'error', message: 'navigation failed', targetId: 'tab-1' });
    sendWsJson(bws, navigated);
    assert.equal(status.hidden, true);

    // JS prompt dialog inline bar.
    sendWsJson(bws, { type: 'dialog', open: true, dialogType: 'prompt', message: 'Name?', defaultPrompt: 'v1', url: 'http://localhost:5173' });
    const dBar = doc.querySelector('.browser-strip-warn');
    assert.equal(dBar.hidden, false);
    const dInput = dBar.querySelector('input');
    dInput.value = 'v2';
    Array.from(dBar.querySelectorAll('button')).find((b) => b.textContent === 'OK').click();
    assert.ok(bws.sent.some((s) => {
      const m = JSON.parse(s);
      return m.type === 'dialog' && m.action === 'accept' && m.text === 'v2';
    }));

    // 401 auth inline bar.
    sendWsJson(bws, { type: 'authChallenge', open: true, url: 'http://staging.example.com/admin' });
    const aBar = doc.querySelector('.browser-strip-auth');
    assert.equal(aBar.hidden, false);
    const [uInp, pInp] = aBar.querySelectorAll('input');
    uInp.value = 'alice';
    pInp.value = 'pw123';
    aBar.dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
    assert.ok(bws.sent.some((s) => {
      const m = JSON.parse(s);
      return m.type === 'auth' && m.action === 'submit' && m.username === 'alice' && m.password === 'pw123';
    }));
    assert.equal(pInp.value, '');

    // Focus alone left a collapsed menu after the asynchronous mouse round trip.
    const host = pane.querySelector('.browser-native-picker');
    const messages = (type) => bws.sent.map((s) => JSON.parse(s)).filter((m) => m.type === type);
    const clickPage = (clientX, clientY) => {
      for (const type of ['pointerdown', 'pointerup']) {
        canvas.dispatchEvent(new w.MouseEvent(type, { clientX, clientY, bubbles: true, cancelable: true }));
      }
    };
    const openList = (options, x = 150, y = 95) => {
      clickPage(x, y);
      const [down, up] = messages('mouse').slice(-2);
      assert.deepEqual([down.event, up.event], ['down', 'up']);
      sendWsJson(bws, {
        type: 'nativeInput', nativeInput: true, kind: 'select', backendDOMNodeId: 42,
        targetId: 'tab-1', pressId: down.pressId, x: down.x, y: down.y, options,
      });
      const list = host.querySelector('select');
      assert.equal(host.hidden, false);
      assert.ok(list.size > 1, 'one press must expose choices without opening a system picker');
      assert.equal(doc.activeElement, list);
      return list;
    };
    const choose = (list, index) => {
      list.selectedIndex = index;
      list.dispatchEvent(new w.Event('change', { bubbles: true }));
    };
    const short = [{ value: 'us', label: 'US-East', selected: true }, { value: 'eu', label: 'EU-West' }];
    assert.equal(w.HTMLSelectElement.prototype.showPicker, undefined);
    const sel = openList(short);
    assert.equal(host.style.left, '21.875%');
    assert.equal(host.style.top, '18.75%');
    choose(sel, 1);
    assert.equal(host.hidden, true);
    const [pick] = messages('nativeSelect');
    assert.deepEqual([pick.targetId, pick.backendDOMNodeId, pick.value, pick.index], ['tab-1', 42, 'eu', 1]);

    // Run the same page function the viewer sends through CDP, including a repeated choice.
    const apply = w.eval(`(${fs.readFileSync(path.join(HERE, '../../../conveyor/browser/native_pick.js'), 'utf8')})`);
    const field = doc.createElement('select');
    field.append(...short.map((o) => new w.Option(o.label, o.value)));
    doc.body.append(field);
    const events = [];
    for (const type of ['input', 'change']) field.addEventListener(type, () => events.push(type));
    field.disabled = true;
    apply.call(field, pick.value, pick.index, 'select');
    assert.equal(field.value, 'us');
    field.disabled = false;
    apply.call(field, pick.value, pick.index, 'select');
    apply.call(field, pick.value, pick.index, 'select');
    assert.equal(field.value, 'eu');
    assert.deepEqual(events, ['input', 'change']);
    field.remove();

    w.HTMLSelectElement.prototype.showPicker = () => { throw new w.DOMException('No activation'); };
    const long = Array.from({ length: 100 }, (_, i) => ({ value: String(i), selected: i === 98, disabled: i === 99 }));
    canvas.dispatchEvent(new w.WheelEvent('wheel', { deltaY: 120 }));
    const list = openList(long, 609, 419);
    assert.ok(list.size < list.length);
    assert.equal(list.selectedIndex, 98);
    assert.equal(list.options[99].disabled, true);
    choose(list, 99);
    list.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }));
    choose(list, 97);
    list.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    assert.equal(host.hidden, true);
    openList(short);
    const beforeDismiss = messages('mouse').length;
    clickPage(100, 100);
    assert.equal(host.hidden, true);
    assert.equal(messages('mouse').length, beforeDismiss, 'dismissal must not click through to the page');
    for (const change of [navigated, { ...billingTabs, activeTargetId: 'popup-1', tabs: [{ targetId: 'popup-1' }] }]) {
      const stale = openList(short);
      sendWsJson(bws, change);
      assert.equal(host.hidden, true);
      choose(stale, 1);
    }
    delete w.HTMLSelectElement.prototype.showPicker;
    assert.equal(messages('nativeSelect').length, 1, 'cancelled and stale choices must not reach the page');

    // localhost link clicked in pane routes to Virtual Browser, never frame-check.
    const opened = w.DASH_TERM_PAGE.openFromTerminal(local.id, 'http://localhost:5173/docs', { button: 0 });
    assert.equal(opened, true);
    assert.equal(calls.some((c) => String(c.url).includes('/frame-check')), false);
    assert.ok(bws.sent.some((s) => {
      const m = JSON.parse(s);
      return m.type === 'nav' && m.action === 'open' && m.url === 'http://localhost:5173/docs';
    }));
  } finally {
    if (restoreCanvas) restoreCanvas();
    page.close();
  }
});

test('Snap & Annotate freezes frame, maps letterboxed coords, flattens Box/Arrow/Pen/Pin, and uploads to Chat/Terminal', async () => {
  // Bug: corrupt 4-byte PNG fallback, live frames overwriting canvas during Annotate, letterbox offset misalignment, auto-sending Chat drafts, or missing pin notes.
  const local = makeSession();
  const uploads = [];
  const drawOps = [];
  let restoreCanvas = null;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeDefaultFetch([local], uploads),
    setup: (w) => {
      restoreCanvas = installCanvas2dStub(w, drawOps);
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
      w.CT_TERM = Object.freeze({ ...w.CT_TERM, createTermAdapter: fakeCT.createTermAdapter });
      return patchWsOwner(w, []);
    },
  });
  try {
    const { w, doc, sockets, adapters, calls } = page;
    // E7: canvasToPngBlob must reject when 2D context is unavailable instead of returning a corrupt 4-byte header.
    await assert.rejects(
      () => w.DASH_TERM_BROWSER_ANNOT.canvasToPngBlob(doc.createElement('canvas'), false),
      /2D context unavailable/,
    );

    doc.querySelector(`.sitem[data-session-id="${local.id}"]`).click();
    await settle();
    await settle();
    doc.getElementById('btn-browser').click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    openFakeWs(bws);
    sendWsJson(bws, {
      type: 'tabs',
      activeTargetId: 'tab-1',
      tabs: [{ targetId: 'tab-1', title: 'Billing', url: 'http://localhost:5173/billing', active: true }],
    });
    await settle();

    // E14: simulate letterboxed 600x750 dock displaying a 1280x800 frame (187.5px top/bottom bars).
    const canvas = doc.querySelector('.browser-canvas');
    canvas.getBoundingClientRect = () => ({ left: 0, top: 0, width: 600, height: 750, right: 600, bottom: 750 });

    // An SVG hidden property leaves the layer over the canvas, blocking taps and clicks.
    const svg = doc.querySelector('.browser-annot-svg');
    assert.equal(svg.hasAttribute('hidden'), true);

    // E4: Enter Annotate pauses screencast and freezes incoming binary frames while drawing.
    bws.sent.length = 0;
    const annotBtn = doc.querySelector('.browser-bar button[aria-label="Annotate"]');
    annotBtn.click();
    const annotBar = doc.querySelector('.browser-strip-annot');
    assert.equal(annotBar.hidden, false);
    assert.equal(svg.hasAttribute('hidden'), false);
    assert.ok(bws.sent.some((s) => JSON.parse(s).type === 'stream' && JSON.parse(s).active === false));
    assert.equal(svg.style.top, '187.5px');
    bws.sent.length = 0;
    bws.receive(makePacket(99));
    assert.ok(bws.sent.some((s) => JSON.parse(s).type === 'ack'));

    const pickTool = (label) => annotBar.querySelector(`.browser-seg button[aria-label="${label}"]`).click();
    pickTool('Box');
    svg.dispatchEvent(new w.MouseEvent('pointerdown', { clientX: 0, clientY: 187.5 }));
    svg.dispatchEvent(new w.MouseEvent('pointermove', { clientX: 300, clientY: 375 }));
    svg.dispatchEvent(new w.MouseEvent('pointerup'));

    pickTool('Arrow');
    svg.dispatchEvent(new w.MouseEvent('pointerdown', { clientX: 50, clientY: 200 }));
    svg.dispatchEvent(new w.MouseEvent('pointermove', { clientX: 200, clientY: 300 }));
    svg.dispatchEvent(new w.MouseEvent('pointerup'));

    pickTool('Pen');
    svg.dispatchEvent(new w.MouseEvent('pointerdown', { clientX: 10, clientY: 220 }));
    svg.dispatchEvent(new w.MouseEvent('pointermove', { clientX: 20, clientY: 240 }));
    svg.dispatchEvent(new w.MouseEvent('pointerup'));

    pickTool('Numbered pin');
    svg.dispatchEvent(new w.MouseEvent('pointerdown', { clientX: 300, clientY: 375 }));
    const noteInput = doc.querySelector('.browser-pin-input');
    assert.ok(noteInput);
    noteInput.value = 'Fix button spacing';
    noteInput.dispatchEvent(new w.Event('input', { bubbles: true }));

    // Attach to Chat uploads flattened PNG (running real drawAnnotationsOnContext) and populates draft without auto-sending.
    annotBar.querySelector('button[aria-label="Chat"]').click();
    await settle();
    await settle();
    assert.equal(uploads.length, 1);
    assert.equal(uploads[0].url, `/api/terms/${local.id}/upload`);
    assert.equal(uploads[0].headers['Content-Type'], 'application/octet-stream');
    // Verify Box top mapped to y=0 (not letterboxed y=200) and Arrow/Pen/Pin were drawn.
    const boxRect = drawOps.find((op) => op.op === 'strokeRect');
    assert.ok(boxRect, 'expected Box strokeRect on flattened canvas');
    assert.equal(boxRect.y, 0);
    assert.ok(drawOps.some((op) => op.op === 'arc'), 'expected Pin arc on flattened canvas');
    assert.ok(drawOps.some((op) => op.op === 'fillText' && op.text === '1'), 'expected Pin label on flattened canvas');
    // Verify Chat draft contains URL and pin note, attachment pill exists, and /chat/send was never called.
    const noticeText = doc.getElementById('term-notice-text').textContent;
    assert.equal(noticeText, 'Attached browser screenshot to Chat draft.');
    const chatToggle = doc.querySelector('button[data-view-mode="chat"]');
    if (chatToggle) {
      chatToggle.click();
      await settle();
      await settle();
    }
    const chatInput = doc.querySelector('.chat-input');
    assert.ok(chatInput, 'expected .chat-input element');
    assert.match(chatInput.value, /http:\/\/localhost:5173\/billing/);
    assert.match(chatInput.value, /1\. Fix button spacing/);
    assert.equal(doc.querySelectorAll('.chat-pill').length, 1);
    assert.equal(calls.some((c) => String(c.url).includes('/chat/send')), false);
    // Exiting Annotate resumes screencast.
    assert.equal(svg.hasAttribute('hidden'), true);
    assert.ok(bws.sent.some((s) => JSON.parse(s).type === 'stream' && JSON.parse(s).active === true));

    // Insert in Terminal validates and delivers formatted path.
    annotBtn.click();
    annotBar.querySelector('button[aria-label="Insert in Terminal"]').click();
    await settle();
    await settle();
    assert.equal(svg.hasAttribute('hidden'), true);
    assert.equal(uploads.length, 2);
    assert.ok(adapters[0].pasteCalls.some((p) => String(p).includes('/tmp/conveyor-term-uploads/ct-111122223333/snap.png')));
  } finally {
    if (restoreCanvas) restoreCanvas();
    page.close();
  }
});

// Bugs: a click in a scroll waited for a <select> that no scroll moves, and did not wait for one that a pane in a
const loadBrowserFn = (w, file) => {
  const flatParent = fs.readFileSync(path.join(HERE, '../../../conveyor/browser/flat_parent.js'), 'utf8');
  const src = fs.readFileSync(path.join(HERE, '../../../conveyor/browser', file), 'utf8');
  return w.eval(`(${src.replace(/^(function\s+\w+\([^)]*\)\s*\{)/m, `$1\n${flatParent}\n`)})`);
};

// closed shadow root moves, or that a transformed pane moves although its position is fixed.
test('a click waits for a scroll only when the scroll can bring a native input to its place', () => {
  const { window: w } = new JSDOM(`<!doctype html><header style="position: fixed"><select></select></header>
    <div id="host"></div><div id="moving" style="overflow: auto; transform: translateX(0)">
    <div style="position: fixed"><select></select></div></div>`, { runScripts: 'outside-only' });
  const { document } = w;
  const reach = loadBrowserFn(w, 'native_reach.js');
  // jsdom lays nothing out: each element gets its box and its content height here.
  const place = (el, top, bottom, content = bottom - top) => {
    el.getBoundingClientRect = () => ({ left: 0, right: 800, top, bottom });
    Object.defineProperty(el, 'clientHeight', { value: bottom - top });
    Object.defineProperty(el, 'scrollHeight', { value: content, configurable: true });
  };
  place(document.documentElement, 0, 600, 3000); // The page itself scrolls.
  const header = document.querySelector('header select');
  place(header, 0, 30.25);
  assert.equal(reach(400, 300, header), false, 'the fixed header select stays away from the click');
  assert.equal(reach(400, 30, header), true, 'the click is on the last pixel that the fixed select covers in part');
  // Bug: the check rounded the bottom edge up to 31, so a click on a button just below the select waited.
  assert.equal(reach(400, 31, header), false, 'the click is on the first pixel below the fixed select');
  // Bug: every will-change or contain value counted as one that makes the fixed header scroll with the body.
  for (const [style, moves] of [
    ['will-change: opacity', false], ['contain: size', false], ['container-type: inline-size', false],
    ['display: inline; transform: scale(1)', false],
    ['will-change: opacity, transform', true], ['contain: paint', true], ['filter: blur(0)', true],
  ]) {
    document.body.style.cssText = style;
    assert.equal(reach(400, 300, header), moves, `body style "${style}"`);
  }
  document.body.style.cssText = '';

  const root = document.getElementById('host').attachShadow({ mode: 'closed' });
  root.innerHTML = '<div style="overflow: auto"><select></select><select></select></div>';
  const [first, second] = root.querySelectorAll('select');
  place(root.firstChild, 100.4, 200, 900);
  place(first, 100, 130);
  place(second, 400, 430);
  Object.defineProperty(document.documentElement, 'scrollHeight', { value: 600 }); // Now only the panes scroll.
  assert.equal(reach(400, 150, header, second), true, 'the pane brings the second select to the click');
  // Bug: a hit test at pixel 100 finds the pane that starts at 100.4, but the check did not.
  assert.equal(reach(400, 100, second), true, 'the click is on a pixel that the pane covers in part');
  assert.equal(reach(400, 300, header, first, second), false, 'the click is outside the pane');

  const moving = document.getElementById('moving');
  const held = moving.querySelector('select');
  place(moving, 250, 350, 900);
  place(held, 500, 530);
  assert.equal(reach(400, 300, held), true, 'the transformed pane moves the fixed select in it');
});

// Bug: a pseudo-element behind a <select> (such as z-index: -1 or an earlier stacking context) blocked its picker.
test('pseudoAbove compares CSS painting order for pseudo-elements against a select', () => {
  const { window: w } = new JSDOM(`<!doctype html>
    <div id="owner-neg" style="position: relative"></div>
    <select id="sel-zero" style="position: relative; z-index: 0"></select>
    <div id="owner-sc-hi" style="position: relative; z-index: 1">
      <select id="sel-in-hi" style="position: relative; z-index: 0"></select>
    </div>
    <div id="owner-sc-zero" style="position: relative; z-index: 0"></div>
    <select id="sel-after-zero" style="position: relative; z-index: 0"></select>
    <div id="owner-neg-sc" style="position: relative; z-index: -1"></div>
    <select id="sel-after-neg" style="position: relative; z-index: 0"></select>
    <div id="outer-neg-sc" style="position: relative; z-index: -1">
      <div id="inner-carousel" style="position: relative"></div>
    </div>
    <select id="sel-after-outer" style="position: relative; z-index: 0"></select>
    <div id="owner-static" style="position: static">
      <select id="sel-in-static" style="position: static"></select>
    </div>
    <div id="owner-frame" style="position: relative"></div>
    <select id="sel-outside" style="position: relative; z-index: 99"></select>
    <div id="flex-row" style="display: flex">
      <div id="flex-carousel" style="order: 0; z-index: 0">
        <select id="flex-sel-in" style="position: relative; z-index: 0"></select>
      </div>
      <select id="flex-sel" style="order: 0; z-index: 0"></select>
    </div>
    <div id="flex-rev" style="display: flex">
      <select id="flex-rev-sel" style="order: 2; z-index: 0"></select>
      <div id="flex-rev-carousel"></div>
    </div>
    <div id="flex-contents" style="display: flex">
      <div style="display: contents; order: 3">
        <select id="flex-contents-sel" style="position: relative; order: 0; z-index: 0"></select>
      </div>
      <div id="flex-contents-carousel"></div>
    </div>`, { runScripts: 'outside-only' });
  const { document: d } = w;
  const above = loadBrowserFn(w, 'pseudo_order.js');
  const orig = w.getComputedStyle.bind(w);
  const pseudoStyles = new Map();
  w.getComputedStyle = (el, pseudo) => {
    if (pseudo && pseudoStyles.has(`${el.id}|${pseudo}`)) {
      const overrides = pseudoStyles.get(`${el.id}|${pseudo}`);
      const base = { position: 'static', zIndex: 'auto', opacity: '1', isolation: 'auto', mixBlendMode: 'normal',
        transformStyle: 'flat', contain: '', willChange: '', float: 'none', display: 'block', ...overrides };
      return { ...base, getPropertyValue: (name) => base[name] ?? '' };
    }
    return orig(el, pseudo || null);
  };
  const ownerNeg = d.getElementById('owner-neg');
  const selZero = d.getElementById('sel-zero');
  pseudoStyles.set('owner-neg|::before', { position: 'absolute', zIndex: '-1' });
  assert.equal(above.call(ownerNeg, '::before', selZero), false, 'z-index:-1 pseudo behind select');
  pseudoStyles.set('owner-neg|::scroll-button(inline-end)', { position: 'absolute', zIndex: '2' });
  assert.equal(above.call(ownerNeg, '::scroll-button(inline-end)', selZero), true, 'z-index:2 scroll-button above select');
  pseudoStyles.set('owner-neg|::scroll-button(inline-end)', { position: 'absolute', zIndex: '-1' });
  assert.equal(above.call(ownerNeg, '::scroll-button(inline-end)', selZero), false, 'z-index:-1 scroll-button behind select');

  const ownerScHi = d.getElementById('owner-sc-hi');
  const selInHi = d.getElementById('sel-in-hi');
  pseudoStyles.set('owner-sc-hi|::before', { position: 'absolute', zIndex: '-1' });
  assert.equal(above.call(ownerScHi, '::before', selZero), true, 'z-index:1 stacking context paints pseudo above sibling z-index:0');
  assert.equal(above.call(ownerScHi, '::before', selInHi), false, 'z-index:-1 pseudo stays behind child select in same context');

  const ownerScZero = d.getElementById('owner-sc-zero');
  const selAfterZero = d.getElementById('sel-after-zero');
  pseudoStyles.set('owner-sc-zero|::before', { position: 'absolute', zIndex: '999' });
  assert.equal(above.call(ownerScZero, '::before', selAfterZero), false, 'z-index:0 stacking context traps z-index:999 behind later sibling');

  const ownerStatic = d.getElementById('owner-static');
  const selInStatic = d.getElementById('sel-in-static');
  pseudoStyles.set('owner-static|::before', { position: 'static', display: 'inline-block' });
  pseudoStyles.set('owner-static|::after', { position: 'static', display: 'inline-block' });
  assert.equal(above.call(ownerStatic, '::before', selInStatic), false, 'static ::before paints behind child select');
  assert.equal(above.call(ownerStatic, '::after', selInStatic), true, 'inline-block ::after paints above child select');
  pseudoStyles.set('owner-static|::after', { position: 'static', display: 'block' });
  assert.equal(above.call(ownerStatic, '::after', selInStatic), false, 'block ::after paints behind inline-block child select');
  assert.equal(above.call(ownerStatic, '::before', selZero), false, 'static ::before paints behind positioned select');

  const ownerFrame = d.getElementById('owner-frame');
  const selOutside = d.getElementById('sel-outside');
  assert.equal(above.call(ownerFrame, '::backdrop', selOutside), true, '::backdrop paints above outside select');
  assert.equal(above.call(ownerStatic, '::backdrop', selInStatic), false, '::backdrop paints behind its own contained select');
  assert.equal(
    above.call(ownerNeg, '::scroll-button', selZero, { position: 'absolute', 'z-index': '2' }),
    true,
    'CDP-styled z-index:2 ::scroll-button paints above select',
  );
  assert.equal(
    above.call(ownerNeg, '::scroll-button', selZero, { position: 'absolute', 'z-index': '-1' }),
    false,
    'CDP-styled z-index:-1 ::scroll-button paints behind select',
  );
  // E10: ::scroll-button is a layout sibling of its carousel, escaping the carousel's negative stacking context.
  const ownerNegSc = d.getElementById('owner-neg-sc');
  const selAfterNeg = d.getElementById('sel-after-neg');
  pseudoStyles.set('owner-neg-sc|::scroll-button(inline-end)', { position: 'absolute', zIndex: '2' });
  assert.equal(
    above.call(ownerNegSc, '::scroll-button(inline-end)', selAfterNeg),
    true,
    'z-index:2 ::scroll-button(inline-end) escapes z-index:-1 carousel and paints above sibling select',
  );
  assert.equal(
    above.call(ownerNegSc, '::scroll-button', selAfterNeg, { position: 'absolute', 'z-index': '2' }),
    true,
    'CDP-styled z-index:2 ::scroll-button escapes z-index:-1 carousel and paints above sibling select',
  );
  pseudoStyles.set('owner-neg-sc|::scroll-button(inline-end)', { position: 'absolute', zIndex: '-1' });
  assert.equal(
    above.call(ownerNegSc, '::scroll-button(inline-end)', selAfterNeg),
    false,
    'z-index:-1 ::scroll-button(inline-end) still paints behind sibling z-index:0 select',
  );
  const innerCarousel = d.getElementById('inner-carousel');
  const selAfterOuter = d.getElementById('sel-after-outer');
  pseudoStyles.set('inner-carousel|::scroll-button(inline-end)', { position: 'absolute', zIndex: '2' });
  assert.equal(
    above.call(innerCarousel, '::scroll-button(inline-end)', selAfterOuter),
    false,
    '::scroll-button(inline-end) stays inside its carousel parent stacking context',
  );
  // Same stacking tier: ::scroll-button precedes its owner (and child selects).
  pseudoStyles.set('owner-sc-zero|::scroll-button(inline-end)', { position: 'absolute', zIndex: '0' });
  assert.equal(
    above.call(ownerScZero, '::scroll-button(inline-end)', selAfterZero),
    false,
    'z-index:0 ::scroll-button(inline-end) paints behind following sibling z-index:0 select',
  );
  pseudoStyles.set('owner-sc-hi|::scroll-button(inline-end)', { position: 'absolute', zIndex: '1' });
  assert.equal(
    above.call(ownerScHi, '::scroll-button(inline-end)', selInHi),
    false,
    'same-z ::scroll-button(inline-end) precedes its owner and paints behind owner child select',
  );
  // ::scroll-marker-group is also a sibling of its owner, escaping a negative stacking context.
  pseudoStyles.set('owner-neg-sc|::scroll-marker-group', { position: 'absolute', zIndex: '2' });
  assert.equal(
    above.call(ownerNegSc, '::scroll-marker-group', selAfterNeg),
    true,
    'z-index:2 ::scroll-marker-group escapes z-index:-1 carousel and paints above sibling select',
  );
  // Flex/grid order modifies same-tier painting order before DOM order.
  const flexCarousel = d.getElementById('flex-carousel');
  const flexSel = d.getElementById('flex-sel');
  const flexSelIn = d.getElementById('flex-sel-in');
  pseudoStyles.set('flex-carousel|::scroll-button(inline-end)', { position: 'static', zIndex: '0', order: '2' });
  assert.equal(
    above.call(flexCarousel, '::scroll-button(inline-end)', flexSel),
    true,
    'order:2 ::scroll-button(inline-end) paints above later order:0 select in a flex row',
  );
  assert.equal(
    above.call(flexCarousel, '::scroll-button', flexSel, { position: 'static', 'z-index': '0', order: '2' }),
    true,
    'CDP-styled order:2 ::scroll-button paints above later order:0 select in a flex row',
  );
  assert.equal(
    above.call(flexCarousel, '::scroll-button(inline-end)', flexSelIn),
    true,
    'order:2 ::scroll-button(inline-end) paints above select inside its order:0 carousel in a flex row',
  );
  // Out-of-flow children ignore order (treated as 0) and fall back to DOM order.
  pseudoStyles.set('flex-carousel|::scroll-button(inline-end)', { position: 'absolute', zIndex: '0', order: '2' });
  assert.equal(
    above.call(flexCarousel, '::scroll-button(inline-end)', flexSel),
    false,
    'position:absolute ::scroll-button ignores order:2 and falls back to DOM order',
  );
  // Equal order falls back to DOM order.
  flexSel.style.order = '2';
  pseudoStyles.set('flex-carousel|::scroll-button(inline-end)', { position: 'static', zIndex: '0', order: '2' });
  assert.equal(
    above.call(flexCarousel, '::scroll-button(inline-end)', flexSel),
    false,
    'equal order:2 tie falls back to DOM order',
  );
  // Reverse order: later DOM scroll button with lower order paints behind earlier higher-order select.
  const flexRevCarousel = d.getElementById('flex-rev-carousel');
  const flexRevSel = d.getElementById('flex-rev-sel');
  pseudoStyles.set('flex-rev-carousel|::scroll-button(inline-end)', { position: 'static', zIndex: '0', order: '0' });
  assert.equal(
    above.call(flexRevCarousel, '::scroll-button(inline-end)', flexRevSel),
    false,
    'order:0 ::scroll-button(inline-end) paints behind earlier order:2 select in a flex row',
  );
  // E1: display:contents wrapper generates no box, so its order:3 is ignored in favor of the select's order:0.
  const flexContentsCarousel = d.getElementById('flex-contents-carousel');
  const flexContentsSel = d.getElementById('flex-contents-sel');
  pseudoStyles.set('flex-contents-carousel|::scroll-button(inline-end)', { position: 'static', zIndex: '0', order: '2' });
  assert.equal(
    above.call(flexContentsCarousel, '::scroll-button(inline-end)', flexContentsSel),
    true,
    'order:2 ::scroll-button(inline-end) ignores display:contents wrapper order:3 and paints above order:0 select',
  );
});

test('remote browser WS reconnects on close 1012 and Check again re-opens closed socket', async () => {
  // Bug: Board restart (close 1012) left open remote browser dock dead (E2),
  // and Check again on remote missing-engine banner did nothing after server closed WS (E5).
  const remote = makeSession({
    id: 'host-ct-999988887777',
    kind: 'shell-host',
    cli: '',
    label: 'buildbox shell',
    chatSupported: false,
    browserUrl: '',
  });
  let timers;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeDefaultFetch([remote]),
    setup: (w) => {
      timers = installFakeTimers(w);
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${remote.id}"]`).click();
    await settle();
    await settle();
    const btnBrowser = doc.getElementById('btn-browser');
    btnBrowser.click();
    await settle();
    await settle();
    const browserWsSockets = () => sockets.filter((ws) => String(ws.url).includes(`/ws/term/${remote.id}/browser`));
    assert.equal(browserWsSockets().length, 1);
    const ws1 = browserWsSockets()[0];
    openFakeWs(ws1);
    await settle();

    // Board restart close code 1012 schedules reconnect and restores streaming on the new WS.
    ws1.close(1012, 'service restart');
    await settle();
    const remotePane = doc.querySelector(`.pane[data-session-id="${remote.id}"]`);
    assert.match(remotePane.querySelector('.browser-strip-info').textContent, /Reconnecting/);
    timers.flush(400);
    await settle();
    await settle();
    assert.equal(browserWsSockets().length, 2);
    const ws2 = browserWsSockets()[1];
    openFakeWs(ws2);
    await settle();
    assert.ok(ws2.sent.some((s) => JSON.parse(s).type === 'stream' && JSON.parse(s).active === true));

    // Close 1012 while browserMissing is true does not misreport a Board restart as a connection failure.
    sendWsJson(ws2, {
      type: 'browserMissing',
      reason: 'missing-engine',
      hint: 'Update the Conveyor engine on the remote build host.',
    });
    const statusText = remotePane.querySelector('.browser-strip-info');
    statusText.textContent = 'Idle · click or navigate to start';
    ws2.close(1012, 'service restart');
    await settle();
    assert.equal(statusText.textContent.includes('Could not connect to the browser.'), false);
    assert.equal(remotePane.querySelector('.browser-missing').hidden, false);
    const checkAgain = Array.from(remotePane.querySelectorAll('.browser-missing button')).find((b) => b.textContent === 'Check again');
    assert.ok(checkAgain);
    checkAgain.click();
    await settle();
    await settle();
    assert.equal(remotePane.querySelector('.browser-missing').hidden, true);
    assert.equal(browserWsSockets().length, 3);
  } finally {
    page.close();
  }
});

test('non-1012 close shows failure reason, Reload retries, and offline URL submit opens after connect', async () => {
  // Bug (#4699): close listener ignored codes other than 1012, Reload stayed disabled while disconnected,
  // and urlForm ignored send() returning false instead of queuing pendingOpenUrl and reconnecting.
  const local = makeSession({ browserUrl: '' });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeDefaultFetch([local]),
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${local.id}"]`).click();
    await settle();
    await settle();
    doc.getElementById('btn-browser').click();
    await settle();
    await settle();
    const browserWsSockets = () => sockets.filter((ws) => String(ws.url).includes(`/ws/term/${local.id}/browser`));
    assert.equal(browserWsSockets().length, 1);

    const pane = doc.querySelector(`.pane[data-session-id="${local.id}"]`);
    const statusEl = pane.querySelector('.browser-strip-info');
    const urlForm = pane.querySelector('.browser-url-form');
    const urlInput = urlForm.querySelector('.browser-url-input');
    const reloadBtn = pane.querySelector('button[aria-label="Reload"]');

    // Close 1011 with reason updates status line and keeps Reload enabled.
    browserWsSockets()[0].close(1011, 'Python 3.9+ missing');
    await settle();
    assert.match(statusEl.textContent, /Could not connect to the browser\. Python 3\.9\+ missing/);
    assert.equal(reloadBtn.disabled, false);

    // Clicking Reload reconnects.
    reloadBtn.click();
    await settle();
    await settle();
    assert.match(statusEl.textContent, /Connecting…/);
    assert.equal(browserWsSockets().length, 2);

    // Close with empty reason shows base message.
    browserWsSockets()[1].close(1006, '');
    await settle();
    assert.match(statusEl.textContent, /Could not connect to the browser\./);
    assert.equal(statusEl.textContent.includes('Python'), false);

    // Entering an address while disconnected keeps it in pendingOpenUrl, shows Connecting…,
    // and survives HTTP 101 + Close(1011) where real browsers fire open before close with no status frame.
    urlInput.value = 'example.com/hello';
    urlForm.dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    await settle();
    assert.match(statusEl.textContent, /Connecting…/);
    assert.equal(browserWsSockets().length, 3);
    const ws3 = browserWsSockets()[2];
    openFakeWs(ws3);
    ws3.close(1011, 'Python 3.9+ missing');
    await settle();
    assert.equal(
      ws3.sent.some((raw) => JSON.parse(raw).type === 'nav'),
      false,
      `must not flush pendingOpenUrl before server status, got ${ws3.sent.join(', ')}`,
    );
    assert.equal(urlInput.value, 'http://example.com/hello');
    assert.match(statusEl.textContent, /Could not connect to the browser\. Python 3\.9\+ missing/);

    // Reloading after the daemon recovers opens the queued address once the server sends status.
    reloadBtn.click();
    await settle();
    await settle();
    assert.equal(browserWsSockets().length, 4);
    const ws4 = browserWsSockets()[3];
    openFakeWs(ws4);
    sendWsJson(ws4, { type: 'status', running: false, profileLabel: 'Profile 1' });
    await settle();
    assert.ok(
      ws4.sent.some((raw) => {
        const msg = JSON.parse(raw);
        return msg.type === 'nav' && msg.action === 'open' && msg.url === 'http://example.com/hello';
      }),
      `expected queued nav open after connect, got ${ws4.sent.join(', ')}`,
    );
  } finally {
    page.close();
  }
});

function isControlShown(win, el) {
  for (let node = el; node && node.nodeType === 1; node = node.parentElement) {
    if (node.hidden) return false;
    if (win.getComputedStyle(node).display === 'none') return false;
  }
  return Boolean(el);
}

function visibleBrowserButtons(win, doc) {
  const candidates = [
    doc.getElementById('btn-browser'),
    doc.querySelector('#mobile-view-toggle button[data-view-mode="browser"]'),
  ].filter(Boolean);
  return candidates.filter((btn) => isControlShown(win, btn));
}

test('exactly one Browser button stays visible across 390-1280px, standalone and embedded, and stays disabled with reason when locked or empty', async () => {
  // Bug (#4967): terminal-browser.css hid #btn-browser <=700px while terminal.css hid the mobile Browser button >=600px,
  // leaving zero buttons in 600-700px; syncToolbar/syncToggles also hid the button when locked or with no active session.
  const sheets = `${read('terminal.css')}\n${read('terminal-browser.css')}`;
  const applyWidth = (w, doc, style, width, coarse = false, timers = null) => {
    setViewportWidth(w, width);
    const src = coarse ? sheets.replaceAll('(pointer: coarse)', '(min-width: 0px)') : sheets;
    style.textContent = cssAt(width, src);
    w.dispatchEvent(new w.Event('resize'));
    if (timers) timers.flush(150);
  };

  for (const embedded of [false, true]) {
    for (const [label, unlocked, expectedRe] of [
      ['locked', false, /unlock terminals/i],
      ['empty', true, /select an active terminal session/i],
    ]) {
      let style;
      const page = await bootTerminalPage({
        width: 660,
        parentUrl: embedded ? 'https://localhost:8443/?tab=terminal' : null,
        fetchHandler: (target) => {
          const url = String(target);
          if (url === '/api/terms' || url.startsWith('/api/terms?')) {
            return jsonResponse({ mode: 'local', enrolled: true, unlocked, sessions: [], targets: [], foremen: [] });
          }
          throw new Error(`unexpected fetch: ${url}`);
        },
        setup: (w) => {
          style = w.document.createElement('style');
          w.document.head.append(style);
          style.textContent = cssAt(660, sheets);
        },
      });
      try {
        const { w, doc, sockets } = page;
        const mode = embedded ? 'embedded' : 'standalone';
        for (const width of [390, 599, 599.5, 600, 660, 700, 701, 1280]) {
          applyWidth(w, doc, style, width);
          await settle();
          const shown = visibleBrowserButtons(w, doc);
          assert.equal(shown.length, 1, `${mode} ${label} at ${width}px must show 1 Browser button`);
          assert.equal(shown[0].id, width < 600 ? '' : 'btn-browser', `${mode} ${label} handoff at ${width}px`);
          assert.equal(shown[0].disabled, true, `${mode} ${label} at ${width}px must be disabled`);
          assert.match(shown[0].getAttribute('aria-label'), expectedRe, `${mode} ${label} aria-label at ${width}px`);
          assert.match(shown[0].getAttribute('title'), expectedRe, `${mode} ${label} title at ${width}px`);
          if (width >= 600) {
            assert.equal(w.getComputedStyle(doc.getElementById('mobile-view-toggle')).display, 'none', `${mode} ${label} at ${width}px hides empty mobile pill`);
          }
          shown[0].click();
        }
        assert.equal(sockets.filter((ws) => String(ws.url).includes('/browser')).length, 0);
      } finally {
        page.close();
      }
    }
  }

  // Unlocked active sessions: standalone and embedded at 390, 660, 1280px.
  for (const embedded of [false, true]) {
    const sessionA = makeSession({ id: 'ct-vis-a', label: 'Session A', chatSupported: true });
    const sessionB = makeSession({ id: 'ct-vis-b', label: 'Session B', chatSupported: false });
    let style;
    let timers;
    const page = await bootTerminalPage({
      width: 1280,
      parentUrl: embedded ? 'https://localhost:8443/?tab=terminal' : null,
      fetchHandler: makeDefaultFetch([sessionA, sessionB]),
      setup: (w) => {
        timers = installFakeTimers(w);
        style = w.document.createElement('style');
        w.document.head.append(style);
        style.textContent = cssAt(1280, sheets);
      },
    });
    try {
      const { w, doc, sockets } = page;
      const mode = embedded ? 'embedded' : 'standalone';
      const browserWsFor = (id) => sockets.filter((ws) => String(ws.url).includes(`/ws/term/${id}/browser`));

      doc.querySelector(`.sitem[data-session-id="${sessionA.id}"]`).click();
      await settle();
      await settle();
      const wsBefore = browserWsFor(sessionA.id).length;
      assert.equal(wsBefore, 1);
      openFakeWs(browserWsFor(sessionA.id)[0]);
      await settle();

      const btn = doc.getElementById('btn-browser');
      assert.deepEqual(visibleBrowserButtons(w, doc), [btn]);
      assert.equal(btn.disabled, false);
      assert.equal(btn.getAttribute('aria-label'), 'Browser');
      assert.equal(btn.hasAttribute('title'), false);

      // Open and close dock at 1280px.
      btn.click();
      await settle();
      assert.equal(doc.querySelector(`.pane[data-session-id="${sessionA.id}"]`).classList.contains('has-browser'), true);
      btn.click();
      await settle();
      assert.equal(doc.querySelector(`.pane[data-session-id="${sessionA.id}"]`).classList.contains('has-browser'), false);

      // Resize across 390, 599, 599.5, 600, 660, 700, 701, 1280px (including coarse touch at 600px and 660px).
      for (const [width, coarse] of [[390, false], [599, false], [599.5, false], [600, true], [660, true], [660, false], [700, false], [701, false], [1280, false]]) {
        applyWidth(w, doc, style, width, coarse, timers);
        await settle();
        const shown = visibleBrowserButtons(w, doc);
        assert.equal(shown.length, 1, `${mode} active at ${width}px (coarse=${coarse}) must show 1 Browser button`);
        assert.equal(shown[0].id, width < 600 ? '' : 'btn-browser', `${mode} active handoff at ${width}px`);
        assert.equal(shown[0].disabled, false);
      }
      assert.equal(browserWsFor(sessionA.id).length, wsBefore, `${mode} resizing must not restart the browser WS`);

      // Switch between Chat and Terminal views at 390px and 660px.
      applyWidth(w, doc, style, 390, false, timers);
      await settle();
      doc.querySelector('#mobile-view-toggle button[data-view-mode="chat"]').click();
      await settle();
      assert.equal(visibleBrowserButtons(w, doc).length, 1);
      const mobileBrowserBtn = doc.querySelector('#mobile-view-toggle button[data-view-mode="browser"]');
      mobileBrowserBtn.click();
      await settle();
      assert.equal(doc.querySelector(`.pane[data-session-id="${sessionA.id}"]`).classList.contains('has-browser'), true);
      assert.equal(mobileBrowserBtn.getAttribute('aria-pressed'), 'true');
      // Second tap on mobile Browser must close the dock (#4967 E2).
      mobileBrowserBtn.click();
      await settle();
      assert.equal(doc.querySelector(`.pane[data-session-id="${sessionA.id}"]`).classList.contains('has-browser'), false);
      assert.equal(mobileBrowserBtn.getAttribute('aria-pressed'), 'false');
      assert.equal(doc.querySelector('#mobile-view-toggle button[data-view-mode="chat"]').getAttribute('aria-pressed'), 'true');
      mobileBrowserBtn.click();
      await settle();
      assert.equal(doc.querySelector(`.pane[data-session-id="${sessionA.id}"]`).classList.contains('has-browser'), true);
      doc.querySelector('#mobile-view-toggle button[data-view-mode="terminal"]').click();
      await settle();
      assert.equal(doc.querySelector(`.pane[data-session-id="${sessionA.id}"]`).classList.contains('has-browser'), false);

      // Switch to plain shell tab at 660px and back.
      applyWidth(w, doc, style, 660, false, timers);
      await settle();
      doc.querySelector(`.sitem[data-session-id="${sessionB.id}"]`).click();
      await settle();
      await settle();
      assert.deepEqual(visibleBrowserButtons(w, doc), [btn]);
      assert.equal(btn.disabled, false);
      doc.querySelector(`.sitem[data-session-id="${sessionA.id}"]`).click();
      await settle();
      await settle();
      assert.deepEqual(visibleBrowserButtons(w, doc), [btn]);
      assert.equal(browserWsFor(sessionA.id).length, wsBefore, `${mode} tab switch must not restart session A browser WS`);
    } finally {
      page.close();
    }
  }
});
