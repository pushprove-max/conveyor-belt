// SPDX-License-Identifier: Apache-2.0
// jsdom tests for mobile /terminal Virtual Browser PWA UX, pinch zoom, iOS keyboard/IME,
// agent-opened chip, Downloads drawer, and file-chooser uploads (#4668).
import test from 'node:test';
import assert from 'node:assert/strict';

import { read, settle } from './dashboard-view.helpers.mjs';
import { bootTerminalPage, installFakeTimers, makePacket } from './dashboard-view.terminal-helpers.mjs';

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

function makeFetch(sessions, uploads = []) {
  return async (target, opts) => {
    const url = String(target);
    if (url === '/api/terms' || url.startsWith('/api/terms?')) {
      return jsonResponse({
        mode: 'local', enrolled: true, unlocked: true, sessions, targets: [],
        foremen: [], researchClis: {}, researchModels: {}, researchSetup: {}, models: {}, efforts: {},
      });
    }
    if (url === '/api/terms/ticket') {
      return jsonResponse({ ticket: 'tok-mob', sessionId: sessions[0]?.id || 'ct-111122223333', expiresIn: 15 });
    }
    if (url.endsWith('/upload')) {
      uploads.push({ url, headers: opts?.headers || {}, body: opts?.body });
      return jsonResponse({ path: '/tmp/conveyor-term-uploads/ct-111122223333/photo.png', name: 'photo.png', bytes: 12 });
    }
    if (url.includes('/chat')) {
      return jsonResponse({ events: [], cursor: '0', hasMore: false, state: 'idle' });
    }
    return jsonResponse({});
  };
}

function findBrowserWs(sockets) {
  return sockets.find((ws) => String(ws.url).includes('/browser')) || null;
}

function parsedSent(ws) {
  return ws.sent.map((m) => { try { return JSON.parse(m); } catch { return null; } }).filter(Boolean);
}

test('390px mobile toggle shows Term | Chat | Browser and Term | Browser on plain shells without changing viewMode', async () => {
  // Bug (#4668): plain shells hid the mobile Browser switcher, or switching to Browser mutated entry.viewMode and tore down xterm.
  const chatSession = makeSession();
  const shellSession = makeSession({ id: 'ct-shell-111111', kind: 'shell-local', cli: 'shell', label: 'Plain shell', chatSupported: false });
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeFetch([chatSession, shellSession]),
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${chatSession.id}"]`).click();
    await settle();
    await settle();
    const toggle = doc.getElementById('mobile-view-toggle');
    assert.equal(toggle.hidden, false);
    assert.equal(toggle.querySelector('button[data-view-mode="terminal"]').hidden, false);
    assert.equal(toggle.querySelector('button[data-view-mode="chat"]').hidden, false);
    assert.equal(toggle.querySelector('button[data-view-mode="browser"]').hidden, false);

    // Switch to Browser on 390px: pane-browser opens, active button is Browser, stream uses mobile quality profile.
    const bws = findBrowserWs(sockets);
    assert.ok(bws);
    bws.open();
    await settle();
    assert.equal(parsedSent(bws).some((m) => m.type === 'viewport'), false, 'a hidden pane must leave the page alone');
    toggle.querySelector('button[data-view-mode="browser"]').click();
    await settle();
    const pane = doc.querySelector(`.pane[data-session-id="${chatSession.id}"]`);
    assert.equal(pane.querySelector('.pane-browser').hidden, false);
    assert.equal(toggle.querySelector('button[data-view-mode="browser"]').getAttribute('aria-pressed'), 'true');
    const streamMsg = parsedSent(bws).find((m) => m.type === 'stream' && m.active === true);
    assert.ok(streamMsg);
    assert.equal(streamMsg.quality, 50);
    assert.equal(streamMsg.maxWidth, 800);
    // A desktop viewport shrinks the page on a phone until the user taps the layout icon.
    const viewports = parsedSent(bws).filter((m) => m.type === 'viewport');
    assert.deepEqual(viewports.map((m) => [m.mode, m.width, m.mobile]), [['responsive', 390, true]]);
    assert.equal(pane.querySelector('.browser-vp-btn').getAttribute('aria-pressed'), 'true');

    // E3: opening Browser on 390px hides #touch-bar via active-browser-open and disables its buttons.
    const shell = doc.getElementById('term-shell');
    assert.equal(shell.classList.contains('active-browser-open'), true);
    assert.equal(doc.querySelector('#touch-bar button').disabled, true);

    // Switch back to Term keeps xterm pane mounted (not torn down) and restores #touch-bar.
    toggle.querySelector('button[data-view-mode="terminal"]').click();
    await settle();
    assert.equal(pane.querySelector('.pane-browser').hidden, true);
    assert.equal(shell.classList.contains('active-browser-open'), false);
    assert.ok(pane.querySelector('.gcanvas'));

    // Plain shell shows Term | Browser (Chat hidden) and also hides #touch-bar in Browser mode.
    doc.querySelector(`.sitem[data-session-id="${shellSession.id}"]`).click();
    await settle();
    await settle();
    assert.equal(toggle.hidden, false);
    assert.equal(toggle.querySelector('button[data-view-mode="chat"]').hidden, true);
    assert.equal(toggle.querySelector('button[data-view-mode="terminal"]').hidden, false);
    assert.equal(toggle.querySelector('button[data-view-mode="browser"]').hidden, false);
    toggle.querySelector('button[data-view-mode="browser"]').click();
    await settle();
    assert.equal(shell.classList.contains('active-browser-open'), true);
    toggle.querySelector('button[data-view-mode="terminal"]').click();
    await settle();
    assert.equal(shell.classList.contains('active-browser-open'), false);
  } finally {
    page.close();
  }
});

test('iOS hidden-textarea keyboard, IME composition, paste, and local pinch zoom do not oscillate viewport', async () => {
  // Bug (#4668): soft keyboard failed to focus hidden textarea synchronously, dropped IME/paste text,
  // or sent viewport resize commands during pinch zoom or keyboard animation.
  const session = makeSession();
  const page = await bootTerminalPage({
    width: 540,
    fetchHandler: makeFetch([session]),
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    doc.querySelector('#mobile-view-toggle button[data-view-mode="browser"]').click();
    bws.open();
    await settle();

    const pane = doc.querySelector(`.pane[data-session-id="${session.id}"]`);
    const root = pane.querySelector('.pane-browser');
    const vpBtn = root.querySelector('.browser-vp-btn');
    assert.equal(vpBtn.getAttribute('aria-label'), 'Phone layout: tap for desktop');
    assert.equal(parsedSent(bws).find((m) => m.type === 'viewport').width, 540);
    bws.sent.length = 0;
    const kbdBtn = root.querySelector('.browser-mbar-btn');
    const proxy = root.querySelector('.browser-kbd-proxy');
    assert.ok(proxy && proxy.tagName === 'TEXTAREA');

    // Keyboard button focuses hidden textarea synchronously.
    kbdBtn.click();
    assert.equal(doc.activeElement, proxy);

    // IME composition suppresses intermediate input and sends committed text on compositionend.
    proxy.dispatchEvent(new w.Event('compositionstart'));
    proxy.value = 'ni';
    proxy.dispatchEvent(new w.Event('input'));
    assert.equal(parsedSent(bws).some((m) => m.type === 'insertText' && m.text === 'ni'), false);
    const compEnd = new w.Event('compositionend');
    Object.defineProperty(compEnd, 'data', { value: '你好' });
    proxy.dispatchEvent(compEnd);
    assert.ok(parsedSent(bws).some((m) => m.type === 'insertText' && m.text === '你好'));

    // Direct input and paste forward cleanly.
    proxy.value = 'hello 🌍';
    proxy.dispatchEvent(new w.Event('input'));
    assert.ok(parsedSent(bws).some((m) => m.type === 'insertText' && m.text === 'hello 🌍'));

    const pasteEv = new w.Event('paste', { cancelable: true });
    Object.defineProperty(pasteEv, 'clipboardData', { value: { getData: () => 'pasted-text' } });
    proxy.dispatchEvent(pasteEv);
    assert.ok(parsedSent(bws).some((m) => m.type === 'insertText' && m.text === 'pasted-text'));

    // Local two-finger pinch applies CSS transform on canvas and sends zero remote viewport messages.
    const canvas = root.querySelector('.browser-canvas');
    const ts = new w.Event('touchstart', { cancelable: true });
    Object.defineProperty(ts, 'touches', { value: [{ clientX: 100, clientY: 200 }, { clientX: 200, clientY: 200 }] });
    canvas.dispatchEvent(ts);
    const tm = new w.Event('touchmove', { cancelable: true });
    Object.defineProperty(tm, 'touches', { value: [{ clientX: 50, clientY: 200 }, { clientX: 250, clientY: 200 }] });
    canvas.dispatchEvent(tm);
    assert.match(canvas.style.transform, /scale\(2\)/);
    assert.equal(parsedSent(bws).some((m) => m.type === 'viewport'), false);

    // Only the layout icon sends another viewport.
    vpBtn.click();
    assert.equal(vpBtn.getAttribute('aria-label'), 'Desktop layout: tap for phone');
    assert.ok(parsedSent(bws).some((m) => m.type === 'viewport' && m.mode === 'fit'));
    vpBtn.click();
    assert.equal(vpBtn.getAttribute('aria-label'), 'Phone layout: tap for desktop');
    assert.ok(parsedSent(bws).some((m) => m.type === 'viewport' && m.mode === 'responsive'));
  } finally {
    page.close();
  }
});

test('tappable agent-opened chip, mobile Snapshot/Annotate bar, Downloads drawer, and file-chooser upload bridge', async () => {
  // Bug (#4668): narrow/mobile panes lacked the agent-opened chip, mobile bottom bar actions,
  // completed Downloads drawer actions, or file-chooser upload forwarding.
  const session = makeSession();
  const uploads = [];
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeFetch([session], uploads),
  });
  try {
    const { w, doc, sockets } = page;
    const copied = [];
    Object.defineProperty(w.navigator, 'clipboard', {
      configurable: true,
      value: { writeText: async (t) => { copied.push(t); }, readText: async () => 'clip-hi' },
    });

    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    bws.open();
    await settle();

    // Agent navigate shows tappable chip on 390px without stealing focus or opening browser prematurely.
    const pane = doc.querySelector(`.pane[data-session-id="${session.id}"]`);
    const chipBar = pane.querySelector('.browser-chipbar');
    bws.receive(JSON.stringify({ type: 'agentAction', action: 'navigate', url: 'http://localhost:5173/billing' }));
    assert.equal(chipBar.hidden, false);
    assert.match(chipBar.textContent, /Agent opened localhost:5173/);
    assert.equal(pane.querySelector('.pane-browser').hidden, true);

    // Tapping Open Browser hides chip and opens browser.
    chipBar.querySelector('.browser-chip-open').click();
    await settle();
    assert.equal(chipBar.hidden, true);
    assert.equal(pane.querySelector('.pane-browser').hidden, false);

    // Mobile bar exposes Keyboard, Paste, Snapshot, Annotate, Downloads.
    const root = pane.querySelector('.pane-browser');
    const labels = Array.from(root.querySelectorAll('.browser-mobile-bar button')).map((el) => el.textContent);
    assert.deepEqual(labels, ['Keyboard', 'Paste', 'Snapshot', 'Annotate', 'Downloads']);

    // Annotate button in mobile bar activates annotation overlay.
    root.querySelector('.browser-mobile-bar [aria-label="Annotate"]').click();
    const svg = root.querySelector('.browser-annot-svg');
    assert.equal(svg.hasAttribute('hidden'), false);
    root.querySelector('.browser-mobile-bar [aria-label="Annotate"]').click();
    assert.equal(svg.hasAttribute('hidden'), true);

    // Paste button forwards clipboard text.
    root.querySelector('.browser-mobile-bar [aria-label="Paste"]').click();
    await settle();
    assert.ok(parsedSent(bws).some((m) => m.type === 'insertText' && m.text === 'clip-hi'));

    // Downloads drawer renders completed file with Save to device link and Copy host path button.
    bws.receive(JSON.stringify({
      type: 'download',
      download: {
        dlId: 'dl-99',
        filename: 'invoice-2026.pdf',
        hostPath: '/tmp/cb/downloads/ct-111122223333/invoice-2026.pdf',
        state: 'completed',
        receivedBytes: 145408,
        totalBytes: 145408,
      },
    }));
    const dlDrawer = root.querySelector('.browser-dlbar');
    assert.equal(dlDrawer.hidden, false);
    assert.match(dlDrawer.textContent, /invoice-2026\.pdf/);
    assert.match(dlDrawer.textContent, /142 KB/);
    const saveLink = dlDrawer.querySelector('.browser-dl-save');
    assert.equal(saveLink.getAttribute('href'), `/api/terms/${session.id}/browser/download/dl-99`);
    assert.equal(saveLink.getAttribute('download'), 'invoice-2026.pdf');
    dlDrawer.querySelector('.browser-dl-copy').click();
    await settle();
    assert.deepEqual(copied, ['/tmp/cb/downloads/ct-111122223333/invoice-2026.pdf']);

    // File-chooser event shows Upload file to page, uploads via POST /upload, and sends fileChooserResult.
    bws.receive(JSON.stringify({ type: 'fileChooser', open: true, backendNodeId: 77, mode: 'selectSingle' }));
    const chooserBar = root.querySelector('.browser-chooser-bar');
    assert.equal(chooserBar.hidden, false);
    const fileInput = root.querySelector('.browser-file-input');
    const fakeFile = new w.File(['hello-bytes'], 'photo.png', { type: 'image/png' });
    Object.defineProperty(fileInput, 'files', { configurable: true, value: [fakeFile] });
    fileInput.dispatchEvent(new w.Event('change'));
    await settle();
    await settle();
    assert.equal(uploads.length, 1);
    assert.equal(uploads[0].url, `/api/terms/${session.id}/upload`);
    assert.equal(uploads[0].headers['X-File-Name'], 'photo.png');
    assert.ok(parsedSent(bws).some(
      (m) => m.type === 'fileChooserResult' && m.backendNodeId === 77
        && m.files[0] === '/tmp/conveyor-term-uploads/ct-111122223333/photo.png',
    ));
    assert.equal(chooserBar.hidden, true);
  } finally {
    page.close();
  }
});

test('E1 touch pointer events do not double-fire mouse events on canvas', async () => {
  // Bug (E1, #4668): bindBrowserInput dispatched mouse events for pointerType === 'touch',
  // double-clicking every tap alongside touchstart/touchend handlers.
  const session = makeSession();
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeFetch([session]),
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    bws.open();
    doc.querySelector('#mobile-view-toggle button[data-view-mode="browser"]').click();
    await settle();

    const canvas = doc.querySelector(`.pane[data-session-id="${session.id}"] .browser-canvas`);
    bws.sent.length = 0;

    for (const type of ['pointerdown', 'pointermove', 'pointerup']) {
      const ev = new w.Event(type, { cancelable: true });
      Object.defineProperty(ev, 'pointerType', { value: 'touch' });
      Object.defineProperty(ev, 'clientX', { value: 120 });
      Object.defineProperty(ev, 'clientY', { value: 240 });
      Object.defineProperty(ev, 'button', { value: 0 });
      canvas.dispatchEvent(ev);
    }
    assert.equal(parsedSent(bws).filter((m) => m.type === 'mouse').length, 0);

    // Touch tap emits exactly one mouse down + one mouse up.
    const ts = new w.Event('touchstart', { cancelable: true });
    Object.defineProperty(ts, 'touches', { value: [{ clientX: 120, clientY: 240 }] });
    canvas.dispatchEvent(ts);
    const te = new w.Event('touchend', { cancelable: true });
    Object.defineProperty(te, 'touches', { value: [] });
    Object.defineProperty(te, 'changedTouches', { value: [{ clientX: 120, clientY: 240 }] });
    canvas.dispatchEvent(te);
    assert.deepEqual(
      parsedSent(bws).filter((m) => m.type === 'mouse').map((m) => m.event),
      ['down', 'up'],
    );
  } finally {
    page.close();
  }
});

test('mouse moves are sent once per animation frame and before a press or release', async () => {
  // Bug (#4820): every pointermove was sent, far faster than Chromium answers, so later clicks arrived late.
  const session = makeSession();
  const frames = [];
  const page = await bootTerminalPage({
    fetchHandler: makeFetch([session]),
    setup: (w) => { w.requestAnimationFrame = (fn) => frames.push(fn); },
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    bws.open();
    const canvas = doc.querySelector(`.pane[data-session-id="${session.id}"] .browser-canvas`);
    bws.sent.length = 0;
    frames.length = 0;
    const fire = (type, clientX, buttons) => {
      canvas.dispatchEvent(Object.assign(new w.Event(type, { cancelable: true }), {
        pointerType: 'mouse', clientX, clientY: 10, button: 0, buttons,
      }));
    };
    const sent = () => parsedSent(bws).filter((m) => m.type === 'mouse').map((m) => [m.event, m.x, m.buttons]);

    for (const x of [1, 2, 3]) fire('pointermove', x, 0);
    assert.deepEqual(sent(), []);
    assert.equal(frames.length, 1);
    frames.shift()();
    assert.deepEqual(sent(), [['move', 3, 0]]);

    fire('pointermove', 4, 0);
    fire('pointerdown', 5, 1);
    fire('pointermove', 6, 1);
    fire('pointermove', 7, 1);
    fire('pointerup', 8, 0);
    frames.shift()(); // The frame asked for before the press finds no older move to send.
    assert.deepEqual(sent().slice(1), [
      ['move', 4, 0], ['down', 5, undefined], ['move', 7, 1], ['up', 8, undefined],
    ]);

    // A move that waits when the browser tab changes, by the user or by an agent, never reaches the new tab.
    const tabs = [{ targetId: 'T1', title: 'One' }, { targetId: 'T2', title: 'Two' }];
    bws.receive(JSON.stringify({ type: 'tabs', tabs, activeTargetId: 'T1' }));
    bws.sent.length = 0;
    fire('pointermove', 9, 0);
    doc.querySelector('.browser-tab[data-target-id="T2"]').click();
    frames.shift()();
    assert.deepEqual(parsedSent(bws).map((m) => m.action || m.event), ['switchTab']);
    bws.sent.length = 0;
    fire('pointermove', 10, 0);
    bws.receive(JSON.stringify({ type: 'tabs', tabs, activeTargetId: 'T2' }));
    frames.shift()();
    assert.deepEqual(sent(), []);
  } finally {
    page.close();
  }
});

test('a mouse move names the browser tab of the picture on display, not of the tab list', async () => {
  // Bugs: a move over the old tab's picture named no tab, or the new one once its tab update came, so the service
  // gave it to the new tab. After an agent's tab change, which sends no tab list, each move named the old tab.
  const session = makeSession();
  const frames = [];
  const decodes = [];
  const page = await bootTerminalPage({
    fetchHandler: makeFetch([session]),
    setup: (w) => {
      w.requestAnimationFrame = (fn) => frames.push(fn);
      Object.assign(w, { ArrayBuffer, TextDecoder }); // jsdom has no TextDecoder, and the frames are made in this realm.
      w.createImageBitmap = () => new Promise((resolve, reject) => decodes.push({ resolve, reject }));
    },
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    bws.open();
    const canvas = doc.querySelector(`.pane[data-session-id="${session.id}"] .browser-canvas`);
    const tabs = [{ targetId: 'T1', title: 'One' }, { targetId: 'T2', title: 'Two' }];
    const tabUpdate = (activeTargetId) => bws.receive(JSON.stringify({ type: 'tabs', tabs, activeTargetId }));
    const draws = [];
    canvas.getContext = () => ({ drawImage: (bitmap) => draws.push(bitmap.id) });
    const receive = (id, target) => {
      bws.sent.length = 0;
      bws.receive(makePacket(id, 1280, 800, target));
      assert.equal(parsedSent(bws).some((m) => m.type === 'ack'), false, 'a pending decode holds its slot');
      return { id, ...decodes.shift() };
    };
    const closed = [];
    const decoded = async ({ id, resolve, reject }, outcome = 'paint') => {
      const failed = outcome === 'failed';
      bws.sent.length = 0;
      if (failed) reject(new Error('invalid JPEG'));
      else resolve({ id, close: () => closed.push(id) });
      await settle();
      assert.deepEqual(draws.splice(0), outcome === 'paint' ? [id] : [], `frame ${id} (${outcome})`);
      assert.deepEqual(closed.splice(0), failed ? [] : [id]);
      const acks = parsedSent(bws).filter((m) => m.type === 'ack').map((m) => m.count);
      assert.deepEqual(acks, outcome === 'disposed' ? [] : [1]);
    };
    const tabNamedByMove = () => {
      bws.sent.length = 0;
      frames.length = 0;
      canvas.dispatchEvent(Object.assign(new w.Event('pointermove'), { pointerType: 'mouse', clientX: 9, clientY: 9, buttons: 0 }));
      frames.shift()();
      return parsedSent(bws).filter((m) => m.event === 'move').map((m) => m.targetId);
    };

    tabUpdate('T1');
    await decoded(receive(1, 'T1'));
    doc.querySelector('.browser-tab[data-target-id="T2"]').click();
    assert.deepEqual(tabNamedByMove(), ['T1'], 'before the tab update');
    tabUpdate('T2');
    const a = receive(2, 'T2');
    assert.deepEqual(tabNamedByMove(), ['T1'], 'after the tab update, before the first picture is decoded');
    const b = receive(3, 'T1');
    await decoded(a);
    assert.deepEqual(tabNamedByMove(), ['T2'], 'after the first picture');

    const c = receive(4, 'T2');
    await decoded(b);
    assert.deepEqual(tabNamedByMove(), ['T1'], 'after an agent changed the tab with no tab update');
    await decoded(c);
    assert.deepEqual(tabNamedByMove(), ['T2']);

    const older = receive(5, 'T2');
    await decoded(receive(6, 'T1'));
    await decoded(older, 'skip');
    assert.deepEqual(tabNamedByMove(), ['T1'], 'a late picture cannot change the target');

    const valid = receive(7, 'T2');
    await decoded(receive(8, 'T1'), 'failed');
    await decoded(valid);
    assert.deepEqual(tabNamedByMove(), ['T2'], 'a failed decode cannot suppress a valid picture');

    const late = receive(9, 'T1');
    doc.querySelector('#tab-list .gtab-close').click();
    doc.getElementById('end-confirm').click();
    await settle();
    assert.equal(canvas.isConnected, false);
    await decoded(late, 'disposed');
  } finally {
    page.close();
  }
});

test('E2 loopback browserUrl connects viewer WS without showing agent chip or badge', async () => {
  // Bug (E2, #4668): @conveyor_browser holds the internal loopback CDP endpoint; passing it to
  // showAgentChip and setBadge showed a false "Agent opened 127.0.0.1:<port>" chip before navigation.
  const initialSession = makeSession({ browserUrl: '' });
  const updatedSession = makeSession({ browserUrl: 'http://127.0.0.1:20104' });
  let pollSessions = [initialSession];
  const intervals = [];
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: async (target, opts) => {
      const url = String(target);
      if (url === '/api/terms?state=1') {
        return jsonResponse({ mode: 'local', enrolled: true, unlocked: true, sessions: pollSessions });
      }
      return makeFetch(pollSessions)(target, opts);
    },
    setup: (w) => {
      const origSetInterval = w.setInterval.bind(w);
      w.setInterval = (fn, ms, ...args) => {
        intervals.push(fn);
        return origSetInterval(fn, ms, ...args);
      };
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${initialSession.id}"]`).click();
    await settle();
    await settle();
    assert.equal(findBrowserWs(sockets), null);

    // Fire the real activityPoll with the newly assigned internal loopback CDP endpoint.
    pollSessions = [updatedSession];
    for (const fn of intervals) fn();
    await settle();
    await settle();
    await settle();
    const pane = doc.querySelector(`.pane[data-session-id="${initialSession.id}"]`);
    assert.equal(pane.querySelector('.browser-chipbar').hidden, true);
    assert.equal(doc.getElementById('btn-browser').classList.contains('has-badge'), false);
    assert.ok(findBrowserWs(sockets));
  } finally {
    page.close();
  }
});

test('E5 touch helpers reuse exported DASH_TERM_UI and DASH_TERM_BROWSER helpers', async () => {
  // Bug (E5, #4668): touch helpers duplicated isTouchViewport, isSplitViewport, and isRemoteSession.
  const page = await bootTerminalPage({ width: 390, fetchHandler: makeFetch([makeSession()]) });
  try {
    const { w } = page;
    const touchApi = w.DASH_TERM_BROWSER_TOUCH;
    assert.equal(touchApi.isNarrowOrSplit({ innerWidth: 1100 }, {}), false);
    assert.equal(touchApi.isNarrowOrSplit({ innerWidth: 1099 }, {}), true);
    assert.equal(touchApi.isNarrowOrSplit({ innerWidth: 1400 }, { splitIds: ['a', 'b'] }), true);
    assert.equal(touchApi.isMobileViewport(null), false);
    assert.equal(touchApi.isMobileViewport({ innerWidth: 700 }), true);
    assert.equal(touchApi.isMobileViewport({ innerWidth: 1200, matchMedia: () => ({ matches: false }) }), false);
    assert.equal(
      touchApi.downloadHref('host-ct-1', 'dl-1', { id: 'host-ct-1', kind: 'shell-host', repo: 'acme' }),
      '/api/terms/host-ct-1/browser/download/dl-1?repo=acme',
    );
    assert.equal(
      touchApi.downloadHref('ct-1', 'dl-1', { id: 'ct-1', kind: 'foreman', repo: 'acme' }),
      '/api/terms/ct-1/browser/download/dl-1',
    );
  } finally {
    page.close();
  }
});

test('E6 stale chooser upload is ignored after replacement and failed upload clears fileInput.value', async () => {
  // Bug (E6, #4668): uploadChooserFiles sent stale fileChooserResult if a newer chooser opened during
  // upload, and left fileInput.value set on upload failure so re-selecting the same file failed.
  const session = makeSession();
  let resolveFirst;
  let callCount = 0;
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: async (target, opts) => {
      const url = String(target);
      if (url.endsWith('/upload')) {
        callCount += 1;
        if (callCount === 1) {
          return new Promise((resolve) => { resolveFirst = resolve; });
        }
        return { ok: false, status: 500, headers: { get: () => '' }, text: async () => 'disk full', json: async () => ({}) };
      }
      return makeFetch([session])(target, opts);
    },
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    bws.open();
    doc.querySelector('#mobile-view-toggle button[data-view-mode="browser"]').click();
    await settle();

    const root = doc.querySelector(`.pane[data-session-id="${session.id}"] .pane-browser`);
    const chooserBar = root.querySelector('.browser-chooser-bar');
    const fileInput = root.querySelector('.browser-file-input');
    const fakeFile = new w.File(['abc'], 'a.png', { type: 'image/png' });
    Object.defineProperty(fileInput, 'files', { configurable: true, value: [fakeFile] });
    Object.defineProperty(fileInput, 'value', { configurable: true, writable: true, value: 'C:\\fakepath\\a.png' });

    // Start upload for chooser 10, then replace it with chooser 20 while upload is in flight.
    bws.receive(JSON.stringify({ type: 'fileChooser', open: true, backendNodeId: 10, mode: 'selectSingle' }));
    fileInput.dispatchEvent(new w.Event('change'));
    await settle();
    assert.equal(callCount, 1);
    bws.receive(JSON.stringify({ type: 'fileChooser', open: true, backendNodeId: 20, mode: 'selectSingle' }));
    resolveFirst(jsonResponse({ path: '/tmp/conveyor-term-uploads/ct-111122223333/a.png', name: 'a.png', bytes: 3 }));
    await settle();
    await settle();
    assert.equal(parsedSent(bws).some((m) => m.type === 'fileChooserResult' && m.backendNodeId === 10), false);
    assert.equal(chooserBar.hidden, false);

    // Trigger upload failure on chooser 20 and verify fileInput.value is cleared for retry.
    fileInput.value = 'C:\\fakepath\\a.png';
    fileInput.dispatchEvent(new w.Event('change'));
    await settle();
    await settle();
    assert.equal(callCount, 2);
    assert.equal(fileInput.value, '');
    assert.equal(chooserBar.hidden, false);
  } finally {
    page.close();
  }
});

test('E7 zoom pan clamps to unscaled canvas size and Annotate resets local zoom', async () => {
  // Bug (E7, #4668): clampZoomTransform received scaled getBoundingClientRect() width (inflating pan
  // bounds by scale), and entering Annotate left canvas transformed over an untransformed annotSvg.
  const session = makeSession();
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeFetch([session]),
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    bws.open();
    doc.querySelector('#mobile-view-toggle button[data-view-mode="browser"]').click();
    await settle();

    const root = doc.querySelector(`.pane[data-session-id="${session.id}"] .pane-browser`);
    const canvas = root.querySelector('.browser-canvas');
    // Unscaled layout is 390x600; mock getBoundingClientRect to report scaled width at scale(4).
    Object.defineProperty(canvas, 'clientWidth', { configurable: true, value: 390 });
    Object.defineProperty(canvas, 'clientHeight', { configurable: true, value: 600 });
    let reportedScale = 1;
    canvas.getBoundingClientRect = () => ({ left: 0, top: 0, width: 390 * reportedScale, height: 600 * reportedScale });

    // Pinch 1 -> 4x.
    const ts = new w.Event('touchstart', { cancelable: true });
    Object.defineProperty(ts, 'touches', { value: [{ clientX: 100, clientY: 200 }, { clientX: 200, clientY: 200 }] });
    canvas.dispatchEvent(ts);
    const tm = new w.Event('touchmove', { cancelable: true });
    Object.defineProperty(tm, 'touches', { value: [{ clientX: 0, clientY: 200 }, { clientX: 400, clientY: 200 }] });
    canvas.dispatchEvent(tm);
    assert.match(canvas.style.transform, /scale\(4\)/);
    reportedScale = 4;
    const te = new w.Event('touchend', { cancelable: true });
    Object.defineProperty(te, 'touches', { value: [] });
    canvas.dispatchEvent(te);

    // Drag far right: unscaled maxX is 390 * 3 / 2 = 585px (not 1560 * 3 / 2 = 2340px).
    const ps = new w.Event('touchstart', { cancelable: true });
    Object.defineProperty(ps, 'touches', { value: [{ clientX: 0, clientY: 200 }] });
    canvas.dispatchEvent(ps);
    const pm = new w.Event('touchmove', { cancelable: true });
    Object.defineProperty(pm, 'touches', { value: [{ clientX: 2000, clientY: 200 }] });
    canvas.dispatchEvent(pm);
    assert.match(canvas.style.transform, /^translate\(585px(?:, 0px)?\) scale\(4\)$/);

    // Entering Annotate resets local zoom transform so canvas and annotSvg align.
    root.querySelector('.browser-mobile-bar [aria-label="Annotate"]').click();
    assert.equal(root.querySelector('.browser-annot-svg').hasAttribute('hidden'), false);
    assert.equal(canvas.style.transform, '');
  } finally {
    page.close();
  }
});

test('E8 side-by-side browser dock keeps terminal focus restoration and touch bar active until full-pane', async () => {
  // Bug (E8, #4668): isActiveBrowserMode checked termBrowser.isOpen instead of full-pane mode,
  // breaking focus restoration (Find close) and disabling #touch-bar in side-by-side >= 1100px docks.
  const session = makeSession();
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeFetch([session]),
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const termWs = sockets.find((ws) => String(ws.url).includes('/ws/term/') && !String(ws.url).includes('/browser'));
    assert.ok(termWs);
    termWs.open();
    const bws = findBrowserWs(sockets);
    assert.ok(bws);
    bws.open();
    await settle();

    const pane = doc.querySelector(`.pane[data-session-id="${session.id}"]`);
    const adapter = adapters.find((a) => a.el === pane.querySelector('.gcanvas'));
    assert.ok(adapter);
    const shell = doc.getElementById('term-shell');
    const touchBtn = doc.querySelector('#touch-bar button');
    assert.ok(touchBtn);

    // Open side-by-side dock at 1280px: terminal stays visible, so active-browser-open must be false.
    doc.getElementById('btn-browser').click();
    await settle();
    assert.equal(pane.classList.contains('has-browser'), true);
    assert.equal(pane.classList.contains('browser-fullpane'), false);
    assert.equal(shell.classList.contains('active-browser-open'), false);
    assert.equal(touchBtn.disabled, false);

    // Closing Find must still restore focus to the visible terminal in side-by-side mode.
    doc.getElementById('btn-find').click();
    await settle();
    const focusBeforeClose = adapter.focusCalls;
    doc.getElementById('btn-find-close').click();
    await settle();
    assert.equal(adapter.focusCalls, focusBeforeClose + 1);

    // Maximize enters full-pane mode and syncs touch bar + focus suppression.
    const maxBtn = pane.querySelector('.browser-tabs-right [aria-label="Full size"]');
    assert.ok(maxBtn);
    maxBtn.click();
    await settle();
    assert.equal(pane.classList.contains('browser-fullpane'), true);
    assert.equal(shell.classList.contains('active-browser-open'), true);
    assert.equal(touchBtn.disabled, true);
    doc.getElementById('btn-find').click();
    await settle();
    const focusWhileMax = adapter.focusCalls;
    doc.getElementById('btn-find-close').click();
    await settle();
    assert.equal(adapter.focusCalls, focusWhileMax);

    // Restore returns to side-by-side mode and re-enables #touch-bar.
    maxBtn.click();
    await settle();
    assert.equal(pane.classList.contains('browser-fullpane'), false);
    assert.equal(shell.classList.contains('active-browser-open'), false);
    assert.equal(touchBtn.disabled, false);

    // Resizing across 1100px toggles full-pane mode and syncs #touch-bar.
    Object.defineProperty(w, 'innerWidth', { configurable: true, value: 900 });
    w.dispatchEvent(new w.Event('resize'));
    await settle();
    assert.equal(pane.classList.contains('browser-fullpane'), true);
    assert.equal(shell.classList.contains('active-browser-open'), true);
    assert.equal(touchBtn.disabled, true);

    Object.defineProperty(w, 'innerWidth', { configurable: true, value: 1280 });
    w.dispatchEvent(new w.Event('resize'));
    await settle();
    assert.equal(pane.classList.contains('browser-fullpane'), false);
    assert.equal(shell.classList.contains('active-browser-open'), false);
    assert.equal(touchBtn.disabled, false);
  } finally {
    page.close();
  }
});

test('E10 switching Chat and Terminal on wide desktop keeps side-by-side browser dock open', async () => {
  // Bug (E10, #4668): setEntryMode checked termBrowser.isOpen instead of isFullPane, closing
  // and dismissing the column-3 side-by-side Virtual Browser dock on wide desktops.
  const session = makeSession();
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeFetch([session]),
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    assert.ok(bws);
    bws.open();
    await settle();

    const pane = doc.querySelector(`.pane[data-session-id="${session.id}"]`);
    const browserPane = pane.querySelector('.pane-browser');
    const viewToggle = doc.getElementById('view-toggle');
    assert.equal(viewToggle.hidden, false);

    // Open side-by-side dock at 1280px.
    doc.getElementById('btn-browser').click();
    await settle();
    assert.equal(pane.classList.contains('has-browser'), true);
    assert.equal(pane.classList.contains('browser-fullpane'), false);
    assert.equal(browserPane.hidden, false);

    // Click Chat, then Terminal, and press Ctrl+Shift+J (Cmd+Shift+J on Mac): side-by-side dock stays open.
    viewToggle.querySelector('button[data-view-mode="chat"]').click();
    await settle();
    assert.equal(pane.classList.contains('has-browser'), true);
    assert.equal(browserPane.hidden, false);
    assert.equal(pane.classList.contains('is-chat-open'), true);

    viewToggle.querySelector('button[data-view-mode="terminal"]').click();
    await settle();
    assert.equal(pane.classList.contains('has-browser'), true);
    assert.equal(browserPane.hidden, false);
    assert.equal(pane.classList.contains('is-chat-open'), false);

    const isMac = w.CT_TERM_PREFS.isMacPlatform(w);
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'J', ctrlKey: !isMac, metaKey: isMac, shiftKey: true, bubbles: true, cancelable: true }));
    await settle();
    assert.equal(pane.classList.contains('has-browser'), true);
    assert.equal(browserPane.hidden, false);
    assert.equal(pane.classList.contains('is-chat-open'), true);

    // Maximize enters full-pane mode; switching back to Terminal hides the full-pane browser.
    const maxBtn = pane.querySelector('.browser-tabs-right [aria-label="Full size"]');
    assert.ok(maxBtn);
    maxBtn.click();
    await settle();
    assert.equal(pane.classList.contains('browser-fullpane'), true);
    viewToggle.querySelector('button[data-view-mode="terminal"]').click();
    await settle();
    assert.equal(pane.classList.contains('has-browser'), false);
    assert.equal(browserPane.hidden, true);
  } finally {
    page.close();
  }
});

test('F1 Fit to Responsive while pinch-zoomed sends unscaled viewport and resets zoom', async () => {
  // Bug (F1, #4668 follow-up): toggleViewportMode read scaled getBoundingClientRect() and left
  // pinch zoom active, sending a scaled desktop viewport (e.g. 1170px, mobile: false) on a 390px pane.
  const session = makeSession();
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeFetch([session]),
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    bws.open();
    doc.querySelector('#mobile-view-toggle button[data-view-mode="browser"]').click();
    await settle();

    const root = doc.querySelector(`.pane[data-session-id="${session.id}"] .pane-browser`);
    root.querySelector('.browser-vp-btn').click(); // Start the pinch in desktop layout.
    const canvas = root.querySelector('.browser-canvas');
    Object.defineProperty(canvas, 'clientWidth', { configurable: true, value: 390 });
    Object.defineProperty(canvas, 'clientHeight', { configurable: true, value: 600 });
    let reportedScale = 1;
    canvas.getBoundingClientRect = () => ({ left: 0, top: 0, width: 390 * reportedScale, height: 600 * reportedScale });

    // Pinch to 3x (100px -> 300px distance).
    const ts = new w.Event('touchstart', { cancelable: true });
    Object.defineProperty(ts, 'touches', { value: [{ clientX: 100, clientY: 200 }, { clientX: 200, clientY: 200 }] });
    canvas.dispatchEvent(ts);
    const tm = new w.Event('touchmove', { cancelable: true });
    Object.defineProperty(tm, 'touches', { value: [{ clientX: 0, clientY: 200 }, { clientX: 300, clientY: 200 }] });
    canvas.dispatchEvent(tm);
    assert.match(canvas.style.transform, /scale\(3\)/);
    reportedScale = 3;

    bws.sent.length = 0;
    root.querySelector('.browser-vp-btn').click();
    const vpMsgs = parsedSent(bws).filter((m) => m.type === 'viewport');
    assert.deepEqual(vpMsgs, [{ type: 'viewport', mode: 'responsive', width: 390, height: 600, mobile: true }]);
    assert.equal(canvas.style.transform, '');
  } finally {
    page.close();
  }
});

test('F2 hideBrowser blurs kbdProxy and clears kbdFocused so visualViewport refits resume', async () => {
  // Bug (F2, #4668 follow-up): hiding the browser without a blur event left isKbdFocused() true,
  // suppressing watchVisualViewport onHeightChange refits after returning to Terminal/Chat mode.
  const session = makeSession();
  let vv;
  let timers;
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeFetch([session]),
    setup: (w) => {
      timers = installFakeTimers(w);
      vv = new w.EventTarget();
      vv.width = 390;
      vv.height = 844;
      vv.offsetTop = 0;
      vv.offsetLeft = 0;
      vv.scale = 1;
      Object.defineProperty(w, 'visualViewport', { configurable: true, value: vv });
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const bws = findBrowserWs(sockets);
    bws.open();
    doc.querySelector('#mobile-view-toggle button[data-view-mode="browser"]').click();
    await settle();

    const pane = doc.querySelector(`.pane[data-session-id="${session.id}"]`);
    const root = pane.querySelector('.pane-browser');
    const adapter = adapters.find((a) => a.el === pane.querySelector('.gcanvas'));
    assert.ok(adapter);
    const kbdBtn = root.querySelector('.browser-mbar-btn');
    const proxy = root.querySelector('.browser-kbd-proxy');

    // Focus hidden keyboard proxy, then stub blur to a no-op (simulating WebKit display:none skipping blur).
    kbdBtn.click();
    assert.equal(doc.activeElement, proxy);
    assert.equal(kbdBtn.classList.contains('browser-btn-on'), true);
    let blurCalls = 0;
    proxy.blur = () => { blurCalls += 1; };

    // While open and kbdProxy focused, visualViewport height change suppresses terminal fit.
    const fitsWhileOpen = adapter.fitCalls;
    vv.height = 520;
    vv.dispatchEvent(new w.Event('resize'));
    timers.flush(150);
    assert.equal(adapter.fitCalls, fitsWhileOpen);

    // Return to Terminal mode without firing blur on proxy.
    doc.querySelector('#mobile-view-toggle button[data-view-mode="terminal"]').click();
    await settle();
    assert.equal(blurCalls, 1);
    assert.equal(kbdBtn.classList.contains('browser-btn-on'), false);
    assert.equal(root.hidden, true);

    // After hiding, visualViewport resize must trigger terminal fit again.
    const fitsAfterHide = adapter.fitCalls;
    vv.height = 844;
    vv.dispatchEvent(new w.Event('resize'));
    timers.flush(150);
    assert.equal(adapter.fitCalls, fitsAfterHide + 1);
  } finally {
    page.close();
  }
});

test('F3 touch media query keeps tab-strip and annotation controls at least 44px', () => {
  // Bug (F3, #4668 follow-up): tab-strip and annotation controls stayed below 44px on 390px/coarse layouts.
  // Source check because jsdom does not evaluate CSS media queries or compute layout rects.
  const css = read('terminal-browser.css');
  // The close icon fits inside the 42px tab.
  assert.match(css, /\.browser-tab-close \{ width: 34px; height: 42px;/);
  const start = css.indexOf('@media (max-width: 700px), (pointer: coarse)');
  assert.notEqual(start, -1, 'expected touch media query in terminal-browser.css');
  const block = css.slice(start);
  for (const sel of [
    '.browser-tab',
    '.browser-tab-add',
    '.browser-seg button',
    '.browser-swatch',
    '.browser-strip-annot .browser-btn',
  ]) {
    const escaped = sel.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const ruleRe = new RegExp(`(?:^|[,{\\s])${escaped}(?:\\s*,[^{]*|\\s*)\\{([^}]*)\\}`, 'm');
    const m = block.match(ruleRe);
    assert.ok(m, `missing touch rule for ${sel}`);
    assert.match(m[1], /min-height:\s*44px/, `${sel} must set min-height: 44px in touch media query`);
  }
  for (const sel of ['.browser-tab-add', '.browser-seg button', '.browser-swatch']) {
    const escaped = sel.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const ruleRe = new RegExp(`(?:^|[,{\\s])${escaped}(?:\\s*,[^{]*|\\s*)\\{([^}]*)\\}`, 'm');
    const m = block.match(ruleRe);
    assert.match(m[1], /min-width:\s*44px/, `${sel} must set min-width: 44px in touch media query`);
  }
});

test('F5 dead isBrowserKbdElement helper and unused mobileBackBtn/mobileReloadBtn fields are removed', async () => {
  // Bug (F5, #4668 follow-up): dead export isBrowserKbdElement and unused mobileBackBtn/mobileReloadBtn fields lingered.
  const page = await bootTerminalPage({ width: 390, fetchHandler: makeFetch([makeSession()]) });
  try {
    const { w } = page;
    const touchApi = w.DASH_TERM_BROWSER_TOUCH;
    assert.equal('isBrowserKbdElement' in touchApi, false);
    const b = {};
    touchApi.buildTouchDom(b);
    assert.equal('mobileBackBtn' in b, false);
    assert.equal('mobileReloadBtn' in b, false);
  } finally {
    page.close();
  }
});

test('E1 annotation swatches use backgroundColor so inline style preserves background-clip', async () => {
  // Bug (E1, #4668 follow-up): inline background shorthand expanded to background-clip: border-box,
  // overriding background-clip: content-box on touch layouts and painting a solid 44px disc.
  const session = makeSession();
  const page = await bootTerminalPage({ width: 390, fetchHandler: makeFetch([session]) });
  try {
    const { doc } = page;
    doc.querySelector(`.sitem[data-session-id="${session.id}"]`).click();
    await settle();
    await settle();
    const swatches = doc.querySelectorAll(`.pane[data-session-id="${session.id}"] .browser-swatch`);
    assert.ok(swatches.length > 0, 'expected annotation swatches in browser DOM');
    for (const sb of swatches) {
      assert.ok(sb.style.backgroundColor, 'swatch must set inline backgroundColor');
      assert.equal(sb.style.backgroundClip, '', 'swatch inline style must not override background-clip');
    }
  } finally {
    page.close();
  }
});
