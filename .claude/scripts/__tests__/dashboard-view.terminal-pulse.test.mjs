// SPDX-License-Identifier: Apache-2.0
// jsdom tests for the collapsible, resizable /pulse dock on /terminal (#3718).
import assert from 'node:assert/strict';
import { cases, cssAt, read, settle } from './dashboard-view.helpers.mjs';
import { bootTerminalPage, installFakeTimers, jsonResp, resizeWindow } from './dashboard-view.terminal-helpers.mjs';

const test = cases(import.meta.url);

function bootPulsePage({
  url = 'https://localhost:8443/terminal',
  width = 1440,
  sessions = [],
  meHandler = () => jsonResp({ user: 'local', role: 'admin', local: true }),
  clipboard = null,
  setup = null,
} = {}) {
  const eventSources = [];
  const observers = [];
  return bootTerminalPage({
    url,
    width,
    clipboard,
    setup(w) {
      w.EventSource = class FakeEventSource {
        constructor(target) {
          this.url = target;
          eventSources.push(this);
        }
        close() {}
      };
      w.ResizeObserver = class FakeResizeObserver {
        constructor(cb) {
          this.cb = cb;
          this.targets = [];
          observers.push(this);
        }
        observe(el) { this.targets.push(el); }
        disconnect() {}
        trigger() { this.cb([]); }
      };
      if (typeof setup === 'function') setup(w);
    },
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/me' && method === 'GET') return meHandler();
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (target === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}`, sessionId: body.sessionId, expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  }).then((page) => ({ ...page, eventSources, observers }));
}

function installFakeClock(w, start = 10_000) {
  let now = start;
  const origNow = w.Date.now;
  w.Date.now = () => now;
  return {
    advance(ms) { now += ms; },
    restore() { w.Date.now = origNow; },
  };
}

function pointerEvt(w, type, opts = {}) {
  const { pointerId, ...rest } = opts;
  const ev = new w.MouseEvent(type, { bubbles: true, cancelable: true, ...rest });
  if (pointerId !== undefined) Object.defineProperty(ev, 'pointerId', { configurable: true, value: pointerId });
  return ev;
}

// Bug it catches (#3718, D1): Pulse mounted an iframe or hit /me while closed, sandboxed the iframe, opened a
// duplicate parent /events EventSource, failed to remove the iframe on close, or lost terminal focus on close.
test('Pulse starts closed without an iframe, toggles via /me to mount unsandboxed /pulse, and close removes it and restores terminal focus', async () => {
  const sessions = [{ id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const page = await bootPulsePage({ width: 1280, sessions });
  try {
    const { doc, calls, sockets, adapters, eventSources } = page;
    const btnPulse = doc.getElementById('btn-pulse');
    const pulsePane = doc.getElementById('pulse-pane');

    assert.equal(btnPulse.getAttribute('aria-expanded'), 'false');
    assert.equal(pulsePane.hidden, true);
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(calls.filter((c) => c.url === '/me').length, 0);
    assert.equal(eventSources.length, 0);

    // Activate a terminal session so terminal focus restoration can be verified.
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    const focusBefore = adapters[0].focusCalls;

    // Open Pulse -> checks /me and mounts unsandboxed iframe pointing to /pulse.
    btnPulse.click();
    await settle();
    await settle();
    assert.equal(btnPulse.getAttribute('aria-expanded'), 'true');
    assert.equal(pulsePane.hidden, false);
    assert.equal(calls.filter((c) => c.url === '/me').length, 1);
    assert.equal(eventSources.length, 0);
    const iframe = doc.querySelector('#pulse-frame-host iframe');
    assert.ok(iframe, 'expected iframe to mount when Pulse opens');
    assert.equal(iframe.getAttribute('src'), '/pulse');
    assert.equal(iframe.getAttribute('title'), 'Conveyor Pulse');
    assert.equal(iframe.hasAttribute('sandbox'), false);

    // Close button removes iframe, hides dock, persists open:false, and restores terminal focus.
    doc.getElementById('btn-pulse-close').click();
    await settle();
    assert.equal(btnPulse.getAttribute('aria-expanded'), 'false');
    assert.equal(pulsePane.hidden, true);
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(adapters[0].focusCalls, focusBefore + 1);
    assert.equal(JSON.parse(page.w.localStorage.getItem('conveyor-terminal-pulse-1')).open, false);
  } finally {
    page.close();
  }
});

// Bug it catches (#3718, D1): ?pulse=1 failed to open Pulse on load or spawned a shell automatically.
test('?pulse=1 checks /me and mounts /pulse on load without spawning a shell', async () => {
  const page = await bootPulsePage({ url: 'https://localhost:8443/terminal?pulse=1', width: 1280 });
  try {
    const { doc, calls, eventSources } = page;
    assert.equal(doc.getElementById('btn-pulse').getAttribute('aria-expanded'), 'true');
    assert.equal(doc.getElementById('pulse-pane').hidden, false);
    assert.equal(calls.filter((c) => c.url === '/me').length, 1);
    assert.equal(calls.filter((c) => c.url === '/api/terms' && c.opts.method === 'POST').length, 0);
    assert.equal(eventSources.length, 0);
    const iframe = doc.querySelector('#pulse-frame-host iframe');
    assert.ok(iframe);
    assert.equal(iframe.getAttribute('src'), '/pulse');
  } finally {
    page.close();
  }
});

// Bug it catches (#3718, D1): 401 from /me dropped live terminal WebSockets or failed to show Sign in again,
// or a transient non-401/network error was wrongly treated as logout.
test('/me 401 shows Sign in again without dropping terminals, and network/500 errors do not log out', async () => {
  const sessions = [{ id: 's-live', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  let meResult = () => jsonResp({ error: 'unauthorized' }, 401);
  const page = await bootPulsePage({ width: 1280, sessions, meHandler: () => meResult() });
  const clock = installFakeClock(page.w);
  try {
    const { w, doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-live"]').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(sockets[0].readyState, 1);

    // 401 shows Sign in again and mounts no iframe while keeping terminal WS open.
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(doc.getElementById('pulse-auth').hidden, false);
    const signinLink = doc.getElementById('pulse-signin-link');
    assert.equal(signinLink.textContent.trim(), 'Sign in again');
    assert.equal(signinLink.getAttribute('target'), '_blank');
    assert.match(signinLink.getAttribute('rel') || '', /noopener/);
    assert.equal(sockets[0].readyState, 1);

    // Returning focus after re-auth recovers when /me succeeds again past the 5s interval.
    clock.advance(5000);
    meResult = () => jsonResp({ user: 'owner', role: 'admin' }, 200);
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    await settle();
    assert.equal(doc.getElementById('pulse-auth').hidden, true);
    assert.equal(doc.querySelector('#pulse-frame-host iframe').getAttribute('src'), '/pulse');

    // Network error on re-check shows a notice without showing Sign in again or dropping WS.
    doc.getElementById('btn-pulse-close').click();
    meResult = () => Promise.reject(new TypeError('network down'));
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('pulse-auth').hidden, true);
    assert.equal(doc.getElementById('pulse-notice').hidden, false);
    assert.equal(sockets[0].readyState, 1);

    // HTTP 500 on re-check likewise does not show Sign in again or drop WS.
    doc.getElementById('btn-pulse-close').click();
    meResult = () => jsonResp({ error: 'server error' }, 500);
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('pulse-auth').hidden, true);
    assert.equal(doc.getElementById('pulse-notice').hidden, false);
    assert.equal(sockets[0].readyState, 1);
  } finally {
    clock.restore();
    page.close();
  }
});

// Bug it catches (#3718, E2): after Pulse mounted, signing out in another tab left a blocked or stale frame
// because blocked /login loads threw on contentWindow.location and focus only rechecked when authExpired was true.
test('session expiry after mount shows Sign in again on blocked frame load, window focus, and frame focus without dropping terminals', async () => {
  const sessions = [{ id: 's-live', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  let meResult = () => jsonResp({ user: 'owner', role: 'admin' }, 200);
  const page = await bootPulsePage({ width: 1280, sessions, meHandler: () => meResult() });
  const clock = installFakeClock(page.w);
  try {
    const { w, doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-live"]').click();
    await settle();
    await settle();
    sockets[0].open();
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    const firstIframe = doc.querySelector('#pulse-frame-host iframe');
    assert.ok(firstIframe);

    // 1. Blocked /login frame (frame-ancestors 'none') throws reading contentWindow.location -> checks /me -> 401.
    meResult = () => jsonResp({ error: 'unauthorized' }, 401);
    Object.defineProperty(firstIframe, 'contentWindow', {
      configurable: true,
      get: () => ({ location: { get pathname() { throw new w.Error('SecurityError'); } } }),
    });
    firstIframe.dispatchEvent(new w.Event('load'));
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(doc.getElementById('pulse-auth').hidden, false);
    assert.equal(doc.getElementById('pulse-signin-link').textContent.trim(), 'Sign in again');
    assert.equal(sockets[0].readyState, 1);

    // Re-auth recovers on window focus after the 5s minimum interval.
    clock.advance(5000);
    meResult = () => jsonResp({ user: 'owner', role: 'admin' }, 200);
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    await settle();
    const secondIframe = doc.querySelector('#pulse-frame-host iframe');
    assert.ok(secondIframe);
    assert.equal(doc.getElementById('pulse-auth').hidden, true);

    // 2. Non-401 (500) on window focus keeps the mounted iframe and shows a notice without logging out.
    clock.advance(5000);
    meResult = () => jsonResp({ error: 'server error' }, 500);
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), secondIframe);
    assert.equal(doc.getElementById('pulse-auth').hidden, true);
    assert.equal(doc.getElementById('pulse-notice').hidden, false);

    // 3. 401 on window focus while authExpired is false shows Sign in again without dropping WS.
    clock.advance(5000);
    meResult = () => jsonResp({ error: 'unauthorized' }, 401);
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(doc.getElementById('pulse-auth').hidden, false);
    assert.equal(sockets[0].readyState, 1);

    // Re-auth and fire same-origin load to bind frame focus listener.
    clock.advance(5000);
    meResult = () => jsonResp({ user: 'owner', role: 'admin' }, 200);
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    await settle();
    const thirdIframe = doc.querySelector('#pulse-frame-host iframe');
    assert.ok(thirdIframe);
    const frameWin = thirdIframe.contentWindow;
    thirdIframe.dispatchEvent(new w.Event('load'));
    await settle();

    // 4. 401 on iframe focus shows Sign in again without dropping WS.
    clock.advance(5000);
    meResult = () => jsonResp({ error: 'unauthorized' }, 401);
    frameWin.dispatchEvent(new frameWin.Event('focus'));
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(doc.getElementById('pulse-auth').hidden, false);
    assert.equal(sockets[0].readyState, 1);
  } finally {
    clock.restore();
    page.close();
  }
});

// Bug it catches (#3718, D2): scope toggle failed to encode repo into /pulse?project=<repo>,
// or remounted the iframe automatically when switching terminal tabs instead of on click only.
test('scope switches between /pulse and /pulse?project=<encoded repo> on click only', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'org/my repo', label: 'repo one' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'repo two' },
  ];
  const page = await bootPulsePage({ width: 1280, sessions });
  try {
    const { doc, sockets } = page;
    const btnRepo = doc.getElementById('btn-pulse-repo');
    const btnAll = doc.getElementById('btn-pulse-all');

    assert.equal(btnRepo.disabled, true);
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(btnRepo.disabled, false);

    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe').getAttribute('src'), '/pulse');

    // Switch to This repo -> remounts with encoded repo query.
    btnRepo.click();
    await settle();
    await settle();
    const repoIframe = doc.querySelector('#pulse-frame-host iframe');
    assert.equal(repoIframe.getAttribute('src'), '/pulse?project=org%2Fmy%20repo');

    // Switching terminal tab does NOT remount the iframe.
    doc.querySelector('#srail-list .sitem[data-session-id="s-2"]').click();
    await settle();
    await settle();
    sockets[1].open();
    const afterTabSwitch = doc.querySelector('#pulse-frame-host iframe');
    assert.equal(afterTabSwitch, repoIframe);
    assert.equal(afterTabSwitch.getAttribute('src'), '/pulse?project=org%2Fmy%20repo');

    // Clicking This repo now switches to the newly active repo; All projects switches back to /pulse.
    btnRepo.click();
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe').getAttribute('src'), '/pulse?project=web');

    btnAll.click();
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe').getAttribute('src'), '/pulse');
  } finally {
    page.close();
  }
});

// Bug it catches (#3718, D2): resize separator failed to clamp to [280, min(560, 45vw)], failed to persist width,
// or failed to refit the terminal during drag, keyboard resize, and ResizeObserver callbacks.
test('resize separator clamps width via pointer drag and keyboard, persists width, and refits the terminal', async () => {
  const sessions = [{ id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const page = await bootPulsePage({ width: 1400, sessions });
  try {
    const { w, doc, sockets, adapters, observers } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();

    const pane = doc.getElementById('pulse-pane');
    const resizer = doc.getElementById('pulse-resizer');
    assert.equal(pane.style.width, '360px');
    assert.equal(resizer.getAttribute('aria-valuenow'), '360');

    // Drag left 400px -> would be 760px, clamped to 560px at 1400px viewport.
    const fitsBefore = adapters[0].fitCalls;
    resizer.dispatchEvent(new w.MouseEvent('pointerdown', { button: 0, clientX: 1000, bubbles: true, cancelable: true }));
    w.dispatchEvent(new w.MouseEvent('pointermove', { clientX: 600, bubbles: true }));
    w.dispatchEvent(new w.MouseEvent('pointerup', { clientX: 600, bubbles: true }));
    assert.equal(pane.style.width, '560px');
    assert.equal(resizer.getAttribute('aria-valuenow'), '560');
    assert.ok(adapters[0].fitCalls > fitsBefore);
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-pulse-1')).width, 560);

    // Narrow viewport to 1000px -> max becomes min(560, floor(450)) = 450px.
    const timers = installFakeTimers(w);
    resizeWindow(w, 1000, timers);
    assert.equal(pane.style.width, '450px');
    assert.equal(resizer.getAttribute('aria-valuemax'), '450');

    // Keyboard ArrowRight narrows and Home clamps to 280px; End jumps to 450px.
    resizer.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }));
    assert.equal(pane.style.width, '280px');
    resizer.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true, cancelable: true }));
    assert.equal(pane.style.width, '300px');
    resizer.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }));
    assert.equal(pane.style.width, '450px');

    // ResizeObserver watching pane-host also refits the terminal.
    const paneHost = doc.getElementById('pane-host');
    const obs = observers.find((o) => o.targets.includes(paneHost));
    assert.ok(obs, 'expected ResizeObserver on #pane-host');
    const obsFitsBefore = adapters[0].fitCalls;
    obs.trigger();
    assert.equal(adapters[0].fitCalls, obsFitsBefore);
    timers.flush(150);
    assert.equal(adapters[0].fitCalls, obsFitsBefore + 1);
  } finally {
    page.close();
  }
});

// Bug it catches (#3718, D2, E1): storage events on conveyor-board-layout-2 failed to update /terminal data-theme,
// unrelated keys / sessionStorage erroneously changed it, or theme 'system' set data-theme instead of removing it.
test('storage events for conveyor-board-layout-2 sync /terminal data-theme and remove it for system', async () => {
  const page = await bootPulsePage({
    width: 1280,
    setup(w) {
      w.localStorage.setItem('conveyor-board-layout-2', JSON.stringify({ theme: 'dark' }));
    },
  });
  try {
    const { w, doc } = page;
    assert.equal(doc.documentElement.dataset.theme, 'dark');

    w.localStorage.setItem('conveyor-board-layout-2', JSON.stringify({ theme: 'light' }));
    w.dispatchEvent(new w.StorageEvent('storage', { key: 'unrelated', storageArea: w.localStorage }));
    assert.equal(doc.documentElement.dataset.theme, 'dark');
    w.dispatchEvent(new w.StorageEvent('storage', { key: 'conveyor-board-layout-2', storageArea: w.sessionStorage }));
    assert.equal(doc.documentElement.dataset.theme, 'dark');

    w.dispatchEvent(new w.StorageEvent('storage', { key: 'conveyor-board-layout-2', storageArea: w.localStorage }));
    assert.equal(doc.documentElement.dataset.theme, 'light');

    // Theme 'system' removes data-theme so @media (prefers-color-scheme: light) switches live.
    w.localStorage.setItem('conveyor-board-layout-2', JSON.stringify({ theme: 'system' }));
    w.dispatchEvent(new w.StorageEvent('storage', { key: 'conveyor-board-layout-2', storageArea: w.localStorage }));
    assert.equal(doc.documentElement.hasAttribute('data-theme'), false);
  } finally {
    page.close();
  }
});

// Bug it catches (#4551, D2): Pulse overlaid Split panes and History at 1280px instead of docking beside them,
// failed to stack side-by-side panes when either would be under 360px, or overwrote/failed to restore the user's
// split direction and ratio when Pulse closed.
test('Pulse docks beside Split at 1280px, stacks panes under 360px, and restores direction and ratio on close', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'Pane 1' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'Pane 2' },
  ];
  const page = await bootPulsePage({
    width: 1280,
    sessions,
    setup(w) {
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ splitRatio: 65, splitOrientation: 'horizontal' }));
    },
  });
  try {
    const { w, doc, sockets } = page;
    const shell = doc.getElementById('term-shell');
    const paneHost = doc.getElementById('pane-host');
    const divider = doc.getElementById('split-divider');
    const pulsePane = doc.getElementById('pulse-pane');
    const resizer = doc.getElementById('pulse-resizer');

    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    doc.getElementById('btn-split').click();
    await settle();
    await settle();
    sockets[1].open();

    const orientBtn = doc.querySelector('.pane[data-session-id="s-1"] .pane-act-orient');
    assert.equal(shell.classList.contains('split-mode'), true);
    assert.equal(shell.classList.contains('split-vertical'), false);
    assert.equal(shell.classList.contains('split-auto-stacked'), false);
    assert.equal(paneHost.style.getPropertyValue('--split-ratio'), '65');
    assert.equal(orientBtn.disabled, false);

    // 1280 - 360 - 6 = 914px (907px minus divider); 35% = 317.45px < 360px -> docks (no overlay) and auto-stacks.
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    assert.equal(shell.classList.contains('pulse-open'), true);
    assert.equal(shell.classList.contains('pulse-overlay'), false);
    assert.equal(shell.classList.contains('split-vertical'), true);
    assert.equal(shell.classList.contains('split-auto-stacked'), true);
    assert.equal(divider.getAttribute('aria-orientation'), 'horizontal');
    assert.equal(orientBtn.disabled, true);
    assert.equal(doc.querySelector('.pane[data-session-id="s-1"]').hidden, false);
    assert.equal(doc.querySelector('.pane[data-session-id="s-2"]').hidden, false);
    assert.equal(pulsePane.hidden, false);
    assert.equal(resizer.hidden, false);

    // Stored user prefs must stay intact while auto-stacked.
    const saved = JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1'));
    assert.equal(saved.splitRatio, 65);
    assert.equal(saved.splitOrientation, 'horizontal');

    // In stacked auto mode, ArrowDown/ArrowUp adjust ratio along the vertical axis.
    divider.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true }));
    assert.equal(divider.getAttribute('aria-valuenow'), '70');
    divider.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true, cancelable: true }));
    assert.equal(divider.getAttribute('aria-valuenow'), '65');

    // Closing Pulse restores the user's side-by-side direction and 65/35 ratio.
    doc.getElementById('btn-pulse-close').click();
    await settle();
    assert.equal(shell.classList.contains('pulse-open'), false);
    assert.equal(shell.classList.contains('split-vertical'), false);
    assert.equal(shell.classList.contains('split-auto-stacked'), false);
    assert.equal(divider.getAttribute('aria-orientation'), 'vertical');
    assert.equal(paneHost.style.getPropertyValue('--split-ratio'), '65');
    assert.equal(paneHost.style.getPropertyValue('--split-rest'), '35');
    assert.equal(orientBtn.disabled, false);

    // At 50/50 with rail collapsed at 1280px (453.5px each >= 360px), Pulse docks without stacking.
    divider.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }));
    assert.equal(paneHost.style.getPropertyValue('--split-ratio'), '50');
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    assert.equal(shell.classList.contains('split-vertical'), false);
    assert.equal(shell.classList.contains('split-auto-stacked'), false);

    // Opening the rail (254px) leaves (1280 - 254 - 360 - 6 - 7)/2 = 326.5px < 360px -> auto-stacks.
    doc.getElementById('btn-rail').click();
    assert.equal(shell.classList.contains('rail-collapsed'), false);
    assert.equal(shell.classList.contains('split-vertical'), true);
    assert.equal(shell.classList.contains('split-auto-stacked'), true);

    // Collapsing the rail restores side-by-side; widening Pulse to 560px leaves 353.5px < 360px -> auto-stacks.
    doc.getElementById('btn-rail').click();
    assert.equal(shell.classList.contains('split-vertical'), false);
    resizer.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'End', bubbles: true, cancelable: true }));
    assert.equal(pulsePane.style.width, '560px');
    assert.equal(shell.classList.contains('split-vertical'), true);
    assert.equal(shell.classList.contains('split-auto-stacked'), true);
  } finally {
    page.close();
  }
});

// Bug it catches (#3718, D3): phone Pulse sheet left the terminal interactive, dropped WS/backpressure while open,
// or let closing a modal clear inert from #panes while the sheet remained open.
test('phone viewport renders Pulse sheet with terminal inert while WS writes and acks stay live', async () => {
  const sessions = [{ id: 's-p', kind: 'shell-local', repo: 'api', label: 'Phone shell' }];
  let fakeTimers;
  const page = await bootPulsePage({
    width: 390,
    sessions,
    setup: (w) => { fakeTimers = installFakeTimers(w); },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    const shell = doc.getElementById('term-shell');
    const panes = doc.getElementById('panes');
    const resizer = doc.getElementById('pulse-resizer');

    doc.getElementById('btn-rail').click();
    doc.querySelector('#srail-list .sitem[data-session-id="s-p"]').click();
    await settle();
    await settle();
    sockets[0].open();

    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    assert.equal(shell.classList.contains('pulse-sheet'), true);
    assert.equal(resizer.hidden, true);
    assert.equal(panes.hasAttribute('inert'), true);

    // WebSocket output still renders and sends batched backpressure acks while sheet is open.
    const sentBefore = sockets[0].sent.length;
    const bytes = new TextEncoder().encode('still live');
    sockets[0].receive(bytes.buffer);
    assert.deepEqual(adapters[0].writes, ['still live']);
    fakeTimers.flush(100);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore]), { type: 'ack', bytes: bytes.byteLength });

    // Opening and closing a modal while sheet is open keeps #panes inert.
    doc.getElementById('btn-new').click();
    doc.getElementById('new-cancel').click();
    assert.equal(shell.classList.contains('pulse-sheet'), true);
    assert.equal(panes.hasAttribute('inert'), true);

    // Escape closes the phone Pulse sheet, removes iframe, and clears inert.
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(shell.classList.contains('pulse-sheet'), false);
    assert.equal(panes.hasAttribute('inert'), false);
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
  } finally {
    page.close();
  }
});

// Bug it catches (#3718 follow-up): phone Pulse sheet left #touch-bar enabled and interactive, so Esc,
// Ctrl+C, Paste (including an in-flight clipboard read), or paste events could still reach the hidden PTY.
test('phone Pulse sheet makes touch bar inert and blocks Esc, Ctrl+C, and Paste until closed', async () => {
  const sessions = [{ id: 's-touch', kind: 'shell-local', repo: 'api', label: 'Phone shell' }];
  let readCalls = 0;
  let resolveClip = null;
  let nextClip = 'echo leaked';
  const clipboard = {
    readText: () => {
      readCalls += 1;
      if (nextClip === 'DEFERRED') {
        return new Promise((resolve) => { resolveClip = resolve; });
      }
      return Promise.resolve(nextClip);
    },
  };
  const page = await bootPulsePage({ width: 390, sessions, clipboard });
  try {
    const { w, doc, sockets, adapters } = page;
    const touchBar = doc.getElementById('touch-bar');
    const keys = () => [...touchBar.querySelectorAll('.touch-key')];
    const keyBtn = (id) => touchBar.querySelector(`.touch-key[data-touch-key="${id}"]`);
    const userInputs = () => sockets[0].sent.map((raw) => JSON.parse(raw)).filter((m) => m.type === 'userInput');

    doc.getElementById('btn-rail').click();
    doc.querySelector('#srail-list .sitem[data-session-id="s-touch"]').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(touchBar.hasAttribute('inert'), false);
    assert.ok(keys().every((btn) => !btn.disabled));

    // Start an in-flight clipboard read, arm Ctrl, then open Pulse sheet before readText resolves.
    nextClip = 'DEFERRED';
    keyBtn('Paste').click();
    assert.equal(readCalls, 1);
    keyBtn('Ctrl').click();
    assert.equal(keyBtn('Ctrl').getAttribute('aria-pressed'), 'true');

    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('term-shell').classList.contains('pulse-sheet'), true);
    assert.equal(touchBar.hasAttribute('inert'), true);
    assert.ok(keys().every((btn) => btn.disabled));
    assert.equal(keyBtn('Ctrl').getAttribute('aria-pressed'), 'false');
    assert.equal(keyBtn('Ctrl').classList.contains('on'), false);

    // Resolving the earlier clipboard read while the sheet is open must not paste.
    resolveClip('line1\nline2');
    await settle();
    assert.deepEqual(adapters[0].pasteCalls, []);

    // Tapping Esc, Ctrl+C, or Paste on the touch bar while the sheet is open sends nothing to the PTY.
    const inputsBefore = userInputs().length;
    nextClip = 'echo from-sheet';
    keyBtn('Esc').click();
    keyBtn('Ctrl').click();
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'c', bubbles: true, cancelable: true }));
    keyBtn('Paste').click();
    await settle();
    assert.equal(userInputs().length, inputsBefore);
    assert.equal(readCalls, 1);
    assert.deepEqual(adapters[0].pasteCalls, []);

    // A paste event on #panes while the sheet is open is ignored and sends nothing.
    const pasteEv = new w.Event('paste', { bubbles: true, cancelable: true });
    pasteEv.clipboardData = { getData: () => 'a\nb' };
    doc.getElementById('panes').dispatchEvent(pasteEv);
    assert.equal(pasteEv.defaultPrevented, false);
    assert.deepEqual(adapters[0].pasteCalls, []);

    // Opening and closing a modal while the sheet stays open keeps #touch-bar inert and disabled.
    doc.getElementById('btn-new').click();
    doc.getElementById('new-cancel').click();
    assert.equal(touchBar.hasAttribute('inert'), true);
    assert.ok(keys().every((btn) => btn.disabled));

    // Closing the Pulse sheet clears inert, re-enables touch keys, and restores Esc input.
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(touchBar.hasAttribute('inert'), false);
    assert.ok(keys().every((btn) => !btn.disabled));
    keyBtn('Esc').click();
    assert.deepEqual(userInputs().slice(inputsBefore), [{ type: 'userInput', data: '\x1b' }]);
  } finally {
    page.close();
  }
});

// CSP/stylesheet check: jsdom enforces neither <meta> CSP nor CSS layout rules, so check text directly.
// Bug it catches (#3851, #4551): terminal.html still shipped a <meta http-equiv="Content-Security-Policy"> tag
// blocking addons, WebAssembly decoders, inline images, or fonts; terminal.css still defined pulse-overlay
// (letting Pulse cover Split panes and History at 1280px); or it missed pulse-sheet or data-theme rules.
test('terminal.html has no meta CSP tag and terminal.css defines dock/theme rules without pulse-overlay', () => {
  const html = read('terminal.html');
  assert.doesNotMatch(html, /<meta\b[^>]*http-equiv\s*=\s*["']?Content-Security-Policy/i);

  const sheet = read('terminal.css');
  assert.match(sheet, /:root\[data-theme="dark"\]/);
  assert.match(sheet, /:root\[data-theme="light"\]/);
  assert.doesNotMatch(sheet, /\.shell-app\.pulse-overlay\b/);
  assert.match(cssAt(700, sheet), /\.shell-app\.pulse-sheet\s+\.pulse-dock/);
  assert.match(cssAt(700, sheet), /\.shell-app\.pulse-sheet\s+\.pulse-resizer\s*\{\s*display:\s*none;\s*\}/);
});

// Bug it catches (#3765, D3): /me omitted cache: 'no-store' and fired on every focus/visibilitychange storm.
test('/me uses cache: no-store and throttles focus/visibilitychange rechecks to a 5s minimum interval', async () => {
  const page = await bootPulsePage({ width: 1280 });
  const clock = installFakeClock(page.w, 1000);
  try {
    const { w, doc, calls } = page;
    const meCalls = () => calls.filter((c) => c.url === '/me');

    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    assert.equal(meCalls().length, 1);
    assert.equal(meCalls()[0].opts.cache, 'no-store');

    // Burst of focus/visibilitychange within 5s must not re-fetch /me.
    clock.advance(4999);
    w.dispatchEvent(new w.Event('focus'));
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    assert.equal(meCalls().length, 1);

    // At 5000ms, the recheck fires with cache: 'no-store'.
    clock.advance(1);
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    assert.equal(meCalls().length, 2);
    assert.equal(meCalls()[1].opts.cache, 'no-store');
  } finally {
    clock.restore();
    page.close();
  }
});

// Bug it catches (#3765, D3): keepOnNon401 trapped /login (or an unreadable frame) inside the iframe when /me
// returned 200 or a non-401/network error instead of remounting once or unmounting with a notice.
test('/login iframe load does not stay trapped on non-401 and stops after one retry', async () => {
  let meResult = () => jsonResp({ user: 'owner', role: 'admin' }, 200);
  const page = await bootPulsePage({ width: 1280, meHandler: () => meResult() });
  try {
    const { w, doc, calls } = page;
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    const first = doc.querySelector('#pulse-frame-host iframe');
    assert.ok(first);

    // Same-origin /login load while /me is 200 remounts /pulse instead of trapping /login.
    Object.defineProperty(first, 'contentWindow', {
      configurable: true,
      get: () => ({ location: { pathname: '/login' } }),
    });
    first.dispatchEvent(new w.Event('load'));
    await settle();
    await settle();
    const second = doc.querySelector('#pulse-frame-host iframe');
    assert.ok(second, 'expected retry iframe to mount on /me 200');
    assert.notEqual(second, first);
    assert.equal(second.getAttribute('src'), '/pulse');
    assert.equal(calls.filter((c) => c.url === '/me').length, 2);

    // Second consecutive /login load while /me is 200 unmounts the iframe and shows a notice (no loop).
    Object.defineProperty(second, 'contentWindow', {
      configurable: true,
      get: () => ({ location: { pathname: '/login.html' } }),
    });
    second.dispatchEvent(new w.Event('load'));
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(doc.getElementById('pulse-notice').hidden, false);
    assert.equal(doc.getElementById('pulse-auth').hidden, true);

    // Unreadable frame load with /me 500 unmounts the frame and shows a notice without trapping it.
    meResult = () => jsonResp({ user: 'owner', role: 'admin' }, 200);
    doc.getElementById('btn-pulse-close').click();
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();
    const third = doc.querySelector('#pulse-frame-host iframe');
    assert.ok(third);
    meResult = () => jsonResp({ error: 'server error' }, 500);
    Object.defineProperty(third, 'contentWindow', {
      configurable: true,
      get: () => ({ location: { get pathname() { throw new w.Error('SecurityError'); } } }),
    });
    third.dispatchEvent(new w.Event('load'));
    await settle();
    await settle();
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(doc.getElementById('pulse-notice').hidden, false);
    assert.equal(doc.getElementById('pulse-auth').hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#4548): the Pulse panel head still showed a redundant Open Pulse link and an unlabelled × close button.
test('Pulse panel head omits Open Pulse, labels Close Pulse, and returns focus to Pulse on phone close', async () => {
  const sessions = [{ id: 's-mob', kind: 'shell-local', repo: 'api', label: 'Phone shell' }];
  const page = await bootPulsePage({ width: 390, sessions });
  try {
    const { w, doc, sockets } = page;
    const btnPulse = doc.getElementById('btn-pulse');
    const pulsePane = doc.getElementById('pulse-pane');

    doc.getElementById('btn-rail').click();
    doc.querySelector('#srail-list .sitem[data-session-id="s-mob"]').click();
    await settle();
    await settle();
    sockets[0].open();

    btnPulse.click();
    await settle();
    await settle();

    const head = pulsePane.querySelector('.pulse-dock-bar');
    const closeBtn = doc.getElementById('btn-pulse-close');
    const scope = head.querySelector('.pulse-scope');
    assert.equal(doc.getElementById('pulse-open-link'), null);
    assert.doesNotMatch(head.textContent, /Open Pulse/i);
    assert.equal(closeBtn.textContent.trim(), 'Close Pulse');
    assert.equal(closeBtn.getAttribute('aria-label'), 'Close Pulse');
    assert.equal(closeBtn.getAttribute('title'), 'Close Pulse');
    assert.ok(scope.contains(doc.getElementById('btn-pulse-all')));
    assert.ok(scope.contains(doc.getElementById('btn-pulse-repo')));
    assert.equal(head.firstElementChild, scope);
    assert.ok(head.lastElementChild.contains(closeBtn));

    // CSS rule check: jsdom does not compute stylesheet flex wrapping, so check terminal.css directly.
    const sheet = read('terminal.css');
    assert.doesNotMatch(sheet, /\.pulse-open-link\b/);
    assert.match(sheet, /\.pulse-close-btn\s*\{[^}]*font-size:\s*11px/);

    closeBtn.click();
    await settle();
    assert.equal(pulsePane.hidden, true);
    assert.equal(btnPulse.getAttribute('aria-expanded'), 'false');
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(doc.activeElement, btnPulse);
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-pulse-1')).open, false);
  } finally {
    page.close();
  }
});

// Bug it catches (#3765, D3): mobile Pulse sheet left focus outside #pulse-pane, left .tbar/.srail/.sbar tabbable,
// and failed to clear railSheetOpen (allowing Escape to dismiss the rail sheet behind the Pulse sheet).
test('mobile Pulse sheet moves focus inside, makes chrome inert, and clears railSheetOpen', async () => {
  const sessions = [{ id: 's-mob', kind: 'shell-local', repo: 'api', label: 'Phone shell' }];
  const page = await bootPulsePage({ width: 390, sessions });
  try {
    const { w, doc } = page;
    const shell = doc.getElementById('term-shell');
    const tbar = doc.querySelector('.tbar');
    const srail = doc.getElementById('srail');
    const sbar = doc.getElementById('sbar');
    const pulsePane = doc.getElementById('pulse-pane');

    // Open the rail sheet first on phone, then open the Pulse sheet.
    doc.getElementById('btn-rail').click();
    assert.equal(shell.classList.contains('rail-sheet-open'), true);
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();

    assert.equal(shell.classList.contains('pulse-sheet'), true);
    assert.equal(shell.classList.contains('rail-sheet-open'), false);
    assert.equal(pulsePane.contains(doc.activeElement), true);
    assert.equal(tbar.hasAttribute('inert'), true);
    assert.equal(srail.hasAttribute('inert'), true);
    assert.equal(sbar.hasAttribute('inert'), true);

    // Opening and closing a modal while the sheet stays open preserves inert on .tbar/.srail/.sbar.
    doc.getElementById('btn-new').click();
    doc.getElementById('new-cancel').click();
    assert.equal(tbar.hasAttribute('inert'), true);
    assert.equal(srail.hasAttribute('inert'), true);
    assert.equal(sbar.hasAttribute('inert'), true);

    // Pressing Escape closes the Pulse sheet and clears inert on .tbar/.srail/.sbar.
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(shell.classList.contains('pulse-sheet'), false);
    assert.equal(shell.classList.contains('rail-sheet-open'), false);
    assert.equal(tbar.hasAttribute('inert'), false);
    assert.equal(srail.hasAttribute('inert'), false);
    assert.equal(sbar.hasAttribute('inert'), false);
  } finally {
    page.close();
  }
});

// Bug it catches (#3765, D3): resize drag accepted pointermove from unrelated pointers and ignored window pointercancel.
test('resize drag filters pointermove by pointerId and cleans up on window pointercancel', async () => {
  const page = await bootPulsePage({ width: 1400 });
  try {
    const { w, doc } = page;
    doc.getElementById('btn-pulse').click();
    await settle();
    await settle();

    const shell = doc.getElementById('term-shell');
    const pane = doc.getElementById('pulse-pane');
    const resizer = doc.getElementById('pulse-resizer');
    assert.equal(pane.style.width, '360px');

    resizer.dispatchEvent(pointerEvt(w, 'pointerdown', { button: 0, clientX: 1000, pointerId: 1 }));
    assert.equal(shell.classList.contains('pulse-resizing'), true);

    // Unrelated pointer must not resize the dock.
    w.dispatchEvent(pointerEvt(w, 'pointermove', { clientX: 700, pointerId: 2 }));
    assert.equal(pane.style.width, '360px');

    // Matching pointer resizes; unrelated pointercancel does not end the drag.
    w.dispatchEvent(pointerEvt(w, 'pointermove', { clientX: 900, pointerId: 1 }));
    assert.equal(pane.style.width, '460px');
    w.dispatchEvent(pointerEvt(w, 'pointercancel', { pointerId: 2 }));
    assert.equal(shell.classList.contains('pulse-resizing'), true);

    // Matching window pointercancel ends the drag, clears pulse-resizing, and persists width.
    w.dispatchEvent(pointerEvt(w, 'pointercancel', { pointerId: 1 }));
    assert.equal(shell.classList.contains('pulse-resizing'), false);
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-pulse-1')).width, 460);

    // Further pointermove after pointercancel must not resize the dock.
    w.dispatchEvent(pointerEvt(w, 'pointermove', { clientX: 800, pointerId: 1 }));
    assert.equal(pane.style.width, '460px');
  } finally {
    page.close();
  }
});
