// SPDX-License-Identifier: Apache-2.0
// jsdom tests for the dedicated /terminal page (#3708): unlock -> load sessions, New terminal launch
// and WS stream rendering at end of ws open, rail toggle (Full Width), ?open= preselection without
// auto-spawning, modal inert + DASH_FOCUS restore, and F6/Ctrl+Shift+Escape focus escape.
import assert from 'node:assert/strict';
import { JSDOM } from 'jsdom';
import { cases, cssAt, installNotifyStub, read, settle } from './dashboard-view.helpers.mjs';
import { bootTerminalPage, installFakeTimers, jsonResp, loadRealAdapter, makeChatRouter } from './dashboard-view.terminal-helpers.mjs';

const test = cases(import.meta.url);

function bootPage(url, fetchHandler, termAdapter, setup) {
  return bootTerminalPage({ url, fetchHandler, termAdapter, setup });
}

function findButton(doc, text) {
  return [...doc.querySelectorAll('button')].find((b) => b.textContent.trim() === text);
}

// Bug it catches (#3708): clicking "Unlock" did not re-read GET /api/terms to load sessions/targets,
// Start terminal sent unsupported keys or failed to open the tab, or the WS stream did not render/ack.
test('unlock loads sessions, Start terminal opens tab, and WS stream renders at end of ws open', async () => {
  let unlocked = false;
  let fakeTimers;
  const sessions = [{ id: 's-existing', kind: 'shell-local', repo: 'web', label: 'web shell' }];
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api (local checkout + buildbox)' },
    { kind: 'shell-local', repo: 'web', label: 'web' },
  ];
  const created = { id: 's-new', kind: 'shell-local', repo: 'api', label: 'api shell' };
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return unlocked
        ? jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets })
        : jsonResp({ mode: 'local', enrolled: true, unlocked: false });
    }
    if (url === '/api/terms/unlock' && opts.method === 'POST') {
      assert.deepEqual(JSON.parse(opts.body), {});
      unlocked = true;
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true });
    }
    if (url === '/api/terms' && opts.method === 'POST') {
      const body = JSON.parse(opts.body);
      assert.deepEqual(body, { kind: 'foreman', repo: 'api', cli: 'claude' });
      sessions.push(created);
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return jsonResp({ ticket: 'tok-123', sessionId: 's-new', expiresIn: 15 });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  }, undefined, (w) => {
    fakeTimers = installFakeTimers(w);
  });
  try {
    const { doc, calls, sockets, adapters } = page;
    assert.equal(doc.getElementById('empty-title').textContent, 'Terminals locked');
    findButton(doc, 'Unlock terminals').click();
    assert.equal(doc.getElementById('unlock-password'), null);
    assert.equal(doc.getElementById('unlock-code-row').hidden, true);
    doc.getElementById('unlock-submit').click();
    await settle();
    await settle();

    // Unlock closed modal and re-read GET /api/terms to load existing sessions.
    assert.equal(doc.getElementById('modal-unlock').hidden, true);
    assert.equal(doc.querySelectorAll('#tab-list .gtab').length, 1);
    assert.equal(calls.filter((c) => c.url === '/api/terms' && !c.opts.method).length, 2);

    // Select "api (local checkout + buildbox)" and "Claude Code", then click "Start terminal".
    doc.getElementById('btn-new').click();
    const projectSel = doc.getElementById('new-project');
    const apiOpt = [...projectSel.options].find((o) => o.textContent === 'api (local checkout + buildbox)');
    assert.ok(apiOpt, 'expected project option label');
    projectSel.value = apiOpt.value;
    const cliSel = doc.getElementById('new-cli');
    const claudeOpt = [...cliSel.options].find((o) => o.textContent === 'Claude Code');
    assert.ok(claudeOpt, 'expected Claude Code option');
    cliSel.value = claudeOpt.value;
    cliSel.dispatchEvent(new page.w.Event('change'));
    assert.equal(doc.getElementById('new-cli-note').hidden, true);
    assert.doesNotMatch(doc.getElementById('modal-new').textContent, /Following|later updates/i);
    assert.match(doc.getElementById('new-choice-desc').textContent, /Foreman with Claude Code in api\./i);

    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();

    // New tab opened, ticket requested, WS opened with exact subprotocols.
    const tabs = [...doc.querySelectorAll('#tab-list .gtab')];
    assert.equal(tabs.length, 2);
    assert.ok(tabs[1].classList.contains('active'));
    assert.equal(sockets.length, 1);
    assert.equal(sockets[0].url, 'wss://localhost:8443/ws/term/s-new?cols=120&rows=36');
    assert.deepEqual([...sockets[0].protocols], ['conveyor-term-v1', 'conveyor-ticket-tok-123']);

    // At end of ws open: connected state, resize sent, adapter focused, stream bytes rendered and acked.
    sockets[0].open();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
    assert.deepEqual(JSON.parse(sockets[0].sent[0]), { type: 'resize', cols: 120, rows: 36 });
    assert.equal(adapters[0].focusCalls, 1);

    const payload = new TextEncoder().encode('hello ghostty');
    sockets[0].receive(payload.buffer);
    assert.deepEqual(adapters[0].writes, ['hello ghostty']);
    fakeTimers.flush(100);
    assert.deepEqual(JSON.parse(sockets[0].sent[1]), { type: 'ack', bytes: payload.byteLength });

    // User input refreshes idle TTL (userInput JSON); terminal replies travel as raw binary frames.
    adapters[0].emitInput('ls\r');
    assert.deepEqual(JSON.parse(sockets[0].sent[2]), { type: 'userInput', data: 'ls\r' });
    adapters[0].emitReply('\x1b[?1;2c');
    assert.ok(sockets[0].sent[3] instanceof page.w.Uint8Array);
  } finally {
    page.close();
  }
});

// Bug it catches (#3708): rail toggle did not enter Full Width, ?open= auto-spawned a session instead of
// preselecting, or modals failed to mark Ghostty inert and restore DASH_FOCUS on close.
test('rail toggle enters Full Width, ?open= preselects without spawning, and modals manage inert + DASH_FOCUS', async () => {
  let unlocked = false;
  const targets = [
    { kind: 'shell-local', repo: 'web', label: 'web' },
    { kind: 'shell-local', repo: 'api', label: 'api (local checkout + buildbox)' },
  ];
  const page = await bootPage('https://localhost:8443/terminal?open=foreman:api', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp(unlocked
        ? { mode: 'local', enrolled: true, unlocked: true, sessions: [], targets }
        : { mode: 'local', enrolled: true, unlocked: false });
    }
    if (url === '/api/terms/unlock' && opts.method === 'POST') {
      assert.deepEqual(JSON.parse(opts.body), {});
      unlocked = true;
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true });
    }
    if (url === '/api/terms' && opts.method === 'POST') {
      throw new Error('?open= must never auto-spawn POST /api/terms');
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, calls, focusLog, w } = page;
    const shell = doc.getElementById('term-shell');
    const panes = doc.getElementById('panes');
    const railBtn = doc.getElementById('btn-rail');

    // Rail toggle enters Full Width and toggles back.
    assert.equal(shell.classList.contains('rail-collapsed'), false);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'true');
    railBtn.click();
    assert.equal(shell.classList.contains('rail-collapsed'), true);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'false');
    doc.getElementById('btn-rail-hide').click();
    assert.equal(shell.classList.contains('rail-collapsed'), false);
    assert.equal(railBtn.getAttribute('aria-expanded'), 'true');

    // Open Unlock modal from a specific button -> sets shell & panes inert; Cancel clears inert & restores focus.
    const opener = doc.getElementById('btn-empty-unlock');
    opener.focus();
    opener.click();
    assert.equal(doc.getElementById('modal-unlock').hidden, false);
    assert.equal(shell.hasAttribute('inert'), true);
    assert.equal(panes.hasAttribute('inert'), true);
    doc.getElementById('unlock-cancel').click();
    assert.equal(doc.getElementById('modal-unlock').hidden, true);
    assert.equal(shell.hasAttribute('inert'), false);
    assert.equal(panes.hasAttribute('inert'), false);
    assert.equal(focusLog.at(-1), opener);

    // Unlocking with pending ?open=foreman:api opens New terminal preselected without POST /api/terms.
    opener.click();
    assert.equal(doc.getElementById('unlock-password'), null);
    assert.equal(doc.getElementById('unlock-code-row').hidden, true);
    doc.getElementById('unlock-submit').click();
    await settle();
    await settle();

    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-project').value, 'api');
    assert.equal(doc.getElementById('new-cli').value, 'claude');
    assert.equal(shell.hasAttribute('inert'), true);
    assert.equal(panes.hasAttribute('inert'), true);
    assert.equal(calls.filter((c) => c.url === '/api/terms' && c.opts.method === 'POST').length, 0);

    // Escape closes modal, clears inert, and restores focus to a visible control via DASH_FOCUS (opener is now hidden).
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(doc.getElementById('modal-new').hidden, true);
    assert.equal(shell.hasAttribute('inert'), false);
    assert.equal(panes.hasAttribute('inert'), false);
    assert.equal(focusLog.at(-1), doc.getElementById('btn-empty-new'));

    // F6 and Ctrl+Shift+Escape escape focus to topbar when no modal is open; plain Escape passes through.
    const escEv = new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
    doc.dispatchEvent(escEv);
    assert.equal(escEv.defaultPrevented, false);

    const f6Ev = new w.KeyboardEvent('keydown', { key: 'F6', bubbles: true, cancelable: true });
    doc.dispatchEvent(f6Ev);
    assert.equal(f6Ev.defaultPrevented, true);
    assert.equal(focusLog.at(-1), railBtn);

    const cseEv = new w.KeyboardEvent('keydown', { key: 'Escape', ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true });
    doc.dispatchEvent(cseEv);
    assert.equal(cseEv.defaultPrevented, true);
    assert.equal(focusLog.at(-1), railBtn);
  } finally {
    page.close();
  }
});

// Bug it catches (#3708, E2): double-activating one session while adapter.mount() or POST /api/terms/ticket
// is pending mounted two Ghostty adapters and opened two WebSockets, or locking after open failed to dispose them.
test('concurrent session activations mount one adapter and open one WebSocket; lock after open disposes them', async () => {
  const sessions = [{ id: 's-race', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  let mountCalls = 0;
  let resolveMount;
  let resolveTicket;
  const createdAdapters = [];
  const customTerm = {
    createTermAdapter() {
      const rec = { disposed: false, el: null };
      createdAdapters.push(rec);
      return {
        mount(el) {
          mountCalls += 1;
          rec.el = el;
          return new Promise((resolve) => { resolveMount = () => resolve({ cols: 80, rows: 24 }); });
        },
        onUserInput() { return () => {}; },
        onTermReply() { return () => {}; },
        onProgressChange() { return () => {}; },
        fit() { return { cols: 80, rows: 24 }; },
        focusQuiet() {},
        dispose() { rec.disposed = true; },
      };
    },
  };
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: true, sessions, targets: [] });
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return new Promise((resolve) => { resolveTicket = () => resolve(jsonResp({ ticket: 'tok-race' })); });
    }
    if (url === '/api/terms/lock' && opts.method === 'POST') {
      return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: false });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  }, customTerm);
  try {
    const { doc, calls, sockets } = page;
    // Double-click rail button: second click happens after renderChrome() replaces the button while mount() is pending.
    doc.querySelector('#srail-list .sitem').click();
    doc.querySelector('#srail-list .sitem').click();
    assert.equal(mountCalls, 1);

    resolveMount();
    await settle();
    await settle();
    // Click tab again while POST /api/terms/ticket is still in flight.
    doc.querySelector('#tab-list .gtab').click();
    await settle();
    assert.equal(calls.filter((c) => c.url === '/api/terms/ticket').length, 1);

    resolveTicket();
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    assert.equal(createdAdapters.length, 1);

    // Lock closes the tab cleanly.
    doc.getElementById('btn-lock-toggle').click();
    await settle();
    assert.equal(createdAdapters[0].disposed, true);
    assert.equal(sockets[0].readyState, 3);
  } finally {
    page.close();
  }
});

// Bug it catches (#3708, E2): locking while mount() is still pending leaked the resolved adapter and
// opened a ticket/WebSocket for a disposed entry.
test('locking while mount is pending disposes late adapter without requesting a ticket', async () => {
  const sessions = [{ id: 's-lock', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  let resolveMount;
  const createdAdapters = [];
  const customTerm = {
    createTermAdapter() {
      const rec = { disposed: false };
      createdAdapters.push(rec);
      return {
        mount() {
          return new Promise((resolve) => { resolveMount = () => resolve({ cols: 80, rows: 24 }); });
        },
        onUserInput() { return () => {}; },
        onTermReply() { return () => {}; },
        onProgressChange() { return () => {}; },
        fit() { return { cols: 80, rows: 24 }; },
        focusQuiet() {},
        dispose() { rec.disposed = true; },
      };
    },
  };
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: true, sessions, targets: [] });
    }
    if (url === '/api/terms/lock' && opts.method === 'POST') {
      return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: false });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  }, customTerm);
  try {
    const { doc, calls, sockets } = page;
    doc.querySelector('#srail-list .sitem').click();
    doc.getElementById('btn-lock-toggle').click();
    await settle();
    resolveMount();
    await settle();
    await settle();

    assert.equal(createdAdapters.length, 1);
    assert.equal(createdAdapters[0].disposed, true);
    assert.equal(calls.filter((c) => c.url === '/api/terms/ticket').length, 0);
    assert.equal(sockets.length, 0);
  } finally {
    page.close();
  }
});

// Bug it catches (#3708, E3): adapter.mount() rejection escaped unhandled, left the tab at "Ready" with a
// blank pane and no notice, and blocked retry.
test('adapter mount failure shows notice, sets Error status, disposes failed adapter, and allows retry', async () => {
  const created = { id: 's-fail', kind: 'shell-local', repo: 'api', label: 'api shell' };
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api (local checkout + buildbox)' }];
  let attempt = 0;
  const disposed = [];
  const customTerm = {
    createTermAdapter() {
      const idx = (attempt += 1);
      return {
        async mount() {
          if (idx === 1) throw new Error('WASM failed to load');
          return { cols: 80, rows: 24 };
        },
        onUserInput() { return () => {}; },
        onTermReply() { return () => {}; },
        onProgressChange() { return () => {}; },
        fit() { return { cols: 80, rows: 24 }; },
        focusQuiet() {},
        dispose() { disposed.push(idx); },
      };
    },
  };
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets });
    }
    if (url === '/api/terms' && opts.method === 'POST') return jsonResp(created, 201);
    if (url === '/api/terms/ticket' && opts.method === 'POST') return jsonResp({ ticket: 'tok-retry' });
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  }, customTerm);
  try {
    const { doc, sockets } = page;
    doc.getElementById('btn-new').click();
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();

    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.match(doc.getElementById('banner-disc-text').textContent, /WASM failed to load/);
    assert.equal(doc.getElementById('btn-reconnect').hidden, false);
    assert.equal(doc.getElementById('btn-reconnect').textContent, 'Retry');
    assert.equal(doc.getElementById('term-notice').hidden, true);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Error');
    assert.deepEqual(disposed, [1]);
    assert.equal(sockets.length, 0);

    // Clicking Retry remounts the adapter and succeeds.
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    assert.equal(attempt, 2);
    assert.equal(sockets.length, 1);
  } finally {
    page.close();
  }
});

// Bug it catches (#3709, D1): clicking History detached the live WS or failed to fetch/expand/filter scrollback
// safely, alternate_on notice failed to toggle or auto-open, or Send key failed to emit control bytes as userInput.
test('History loads and filters scrollback while WS stays open, alternate_on notice toggles, and Send key emits control bytes', async () => {
  const sessions = [{ id: 's-1', kind: 'shell-local', repo: 'api', label: 'Foreman · api' }];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return jsonResp({ ticket: 'tok-h1', sessionId: 's-1', expiresIn: 15 });
    }
    if (url === '/api/terms/s-1/history?lines=2000') {
      return jsonResp({
        lines: [
          '09:18:41 wake Card #179 blocked',
          '09:19:05 FAIL retry.test.sh timed out',
          '<img src=x onerror=alert(1)> retry.test.sh',
        ],
        historySize: 3,
        alternateOn: false,
      });
    }
    if (url === '/api/terms/s-1/history?lines=10000') {
      return jsonResp({
        lines: [
          '08:00:00 earlier retry.test.sh line',
          '09:19:05 FAIL retry.test.sh timed out',
        ],
        historySize: 2,
        alternateOn: true,
      });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, calls, sockets, adapters, w } = page;
    const sendkeyMenu = doc.getElementById('sendkey-menu');
    const sendkeySummary = doc.getElementById('sendkey-summary');
    assert.equal(sendkeySummary.textContent.trim(), 'Send key ▸');

    doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();

    // Clicking Send key ▾ while not connected must be blocked by the summary click handler.
    sendkeySummary.click();
    assert.equal(sendkeyMenu.open, false);

    sockets[0].open();

    // Open History overlay; WS stays connected and live output still writes underneath.
    doc.getElementById('btn-history').click();
    await settle();
    assert.equal(doc.getElementById('history-ov').hidden, false);
    assert.equal(doc.getElementById('history-title').textContent, 'History · Last 2,000 lines');
    assert.equal(sockets[0].readyState, 1);
    sockets[0].receive(new TextEncoder().encode('live chunk').buffer);
    assert.deepEqual(adapters[0].writes, ['live chunk']);

    // Filter scrollback safely (no HTML injection) and highlight matching substrings.
    const search = doc.getElementById('history-search');
    search.value = 'retry.test.sh';
    search.dispatchEvent(new w.Event('input'));
    const body = doc.getElementById('history-body');
    assert.equal(body.querySelectorAll('img').length, 0);
    assert.equal(body.querySelectorAll('span.hl').length, 2);
    assert.match(body.textContent, /<img src=x onerror=alert\(1\)>/);
    assert.doesNotMatch(body.textContent, /Card #179 blocked/);

    // Alternate-screen notice stays hidden with plain copy when alternateOn is false; #pane-host is inert and touch bar disabled.
    const note = doc.getElementById('history-note');
    const summary = doc.getElementById('history-note-summary');
    assert.equal(note.hidden, true);
    assert.equal(note.open, false);
    assert.equal(summary.textContent.trim(), 'Alternate screen active');
    assert.doesNotMatch(summary.textContent, /Preview|alternate_on/);
    assert.equal(doc.getElementById('pane-host').hasAttribute('inert'), true);
    assert.equal(doc.getElementById('panes').hasAttribute('inert'), false);
    for (const btn of doc.querySelectorAll('#touch-bar .touch-key')) {
      assert.equal(btn.disabled, true, `touch key ${btn.dataset.touchKey} must be disabled while History is open`);
    }

    // Expand to 10,000 lines with alternateOn: true -> shows and auto-opens notice and keeps search filter.
    doc.getElementById('btn-history-more').click();
    await settle();
    assert.equal(doc.getElementById('history-title').textContent, 'History · Last 10,000 lines');
    assert.equal(note.hidden, false);
    assert.equal(note.open, true);
    summary.click();
    assert.equal(note.open, false);
    summary.click();
    assert.equal(note.open, true);
    assert.match(body.textContent, /earlier retry\.test\.sh line/);
    assert.equal(calls.filter((c) => c.url.includes('/history')).length, 2);

    // Back to live closes overlay, clears inert, hides note, re-enables touch bar, and focuses adapter.
    const focusesBefore = adapters[0].focusCalls;
    findButton(doc, 'Back to live').click();
    assert.equal(doc.getElementById('history-ov').hidden, true);
    assert.equal(note.hidden, true);
    assert.equal(note.open, false);
    assert.equal(doc.getElementById('pane-host').hasAttribute('inert'), false);
    assert.equal(doc.querySelector('#touch-bar .touch-key[data-touch-key="Esc"]').disabled, false);
    assert.equal(adapters[0].focusCalls, focusesBefore + 1);

    // Click Send key ▾ summary and click chords -> emits control bytes as userInput and closes menu.
    const sentBefore = sockets[0].sent.length;
    sendkeySummary.click();
    assert.equal(sendkeyMenu.open, true);
    doc.querySelector('.sendkey-btn[data-key="Ctrl+C"]').click();
    assert.equal(sendkeyMenu.open, false);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore]), { type: 'userInput', data: '\x03' });

    sendkeySummary.click();
    assert.equal(sendkeyMenu.open, true);
    doc.querySelector('.sendkey-btn[data-key="Ctrl+W"]').click();
    assert.equal(sendkeyMenu.open, false);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore + 1]), { type: 'userInput', data: '\x17' });

    sendkeySummary.click();
    assert.equal(sendkeyMenu.open, true);
    doc.querySelector('.sendkey-btn[data-key="Ctrl+V"]').click();
    assert.equal(sendkeyMenu.open, false);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore + 2]), { type: 'userInput', data: '\x16' });

    sendkeySummary.click();
    assert.equal(sendkeyMenu.open, true);
    doc.querySelector('.sendkey-btn[data-key="Esc"]').click();
    assert.equal(sendkeyMenu.open, false);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore + 3]), { type: 'userInput', data: '\x1b' });
  } finally {
    page.close();
  }
});

// Bug it catches (#3709, E2): expanding History to 10,000 lines committed the count before fetch, so a 502 left
// "10,000 lines loaded" disabled over an empty body with no retry button.
test('failed 10,000-line History expansion keeps loaded 2,000 lines and allows retry', async () => {
  const sessions = [{ id: 's-h2', kind: 'shell-local', repo: 'api', label: 'Foreman · api' }];
  let moreCalls = 0;
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return jsonResp({ ticket: 'tok-h2', sessionId: 's-h2', expiresIn: 15 });
    }
    if (url === '/api/terms/s-h2/history?lines=2000') {
      return jsonResp({ lines: ['kept line one', 'kept line two'], historySize: 2, alternateOn: false });
    }
    if (url === '/api/terms/s-h2/history?lines=10000') {
      moreCalls += 1;
      if (moreCalls === 1) return jsonResp('tmux-failed', 502);
      return jsonResp({ lines: ['expanded line 1', 'expanded line 2'], historySize: 2, alternateOn: false });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();
    sockets[0].open();

    doc.getElementById('btn-history').click();
    await settle();
    assert.equal(doc.getElementById('history-title').textContent, 'History · Last 2,000 lines');
    assert.match(doc.getElementById('history-body').textContent, /kept line one/);

    const moreBtn = doc.getElementById('btn-history-more');
    moreBtn.click();
    await settle();
    assert.equal(doc.getElementById('history-error').hidden, false);
    assert.match(doc.getElementById('history-error').textContent, /tmux-failed/);
    assert.equal(doc.getElementById('history-title').textContent, 'History · Last 2,000 lines');
    assert.equal(moreBtn.disabled, false);
    assert.equal(moreBtn.textContent, 'Load 10,000 lines');
    assert.match(doc.getElementById('history-body').textContent, /kept line one/);

    moreBtn.click();
    await settle();
    assert.equal(doc.getElementById('history-error').hidden, true);
    assert.equal(doc.getElementById('history-title').textContent, 'History · Last 10,000 lines');
    assert.equal(moreBtn.disabled, true);
    assert.equal(moreBtn.textContent, '10,000 lines loaded');
    assert.match(doc.getElementById('history-body').textContent, /expanded line 1/);
  } finally {
    page.close();
  }
});

// Bug it catches (#3732, D1): multiline paste opened a confirmation modal instead of sending directly,
// bypassed adapter.paste() bracketed paste, or wrongly prevented single-line paste passthrough.
test('multiline paste sends directly via adapter.paste() without a confirmation modal', async () => {
  const sessions = [{ id: 's-p', kind: 'shell-local', repo: 'api', label: 'Foreman · api' }];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return jsonResp({ ticket: 'tok-p1', sessionId: 's-p', expiresIn: 15 });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, sockets, adapters, w } = page;
    doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();
    sockets[0].open();
    const sentBefore = sockets[0].sent.length;
    const panes = doc.getElementById('panes');

    const firePaste = (text) => {
      const ev = new w.Event('paste', { bubbles: true, cancelable: true });
      ev.clipboardData = { getData: (t) => (t === 'text/plain' ? text : '') };
      panes.dispatchEvent(ev);
      return ev;
    };

    // Single-line paste passes through un-prevented so ghostty-web handles it directly.
    const single = firePaste('git status');
    assert.equal(single.defaultPrevented, false);
    assert.equal(doc.getElementById('modal-paste').hidden, true);
    assert.deepEqual(adapters[0].pasteCalls, []);

    // Four-line paste routes straight through adapter.paste() with bracketed paste and no modal.
    const multiText = [
      'git status --short',
      'conveyor.sh foreman status api',
      '# Check if #179 lock file is still present',
      'ls -la .conveyor/',
    ].join('\n');
    const multi = firePaste(multiText);
    assert.equal(multi.defaultPrevented, true);
    assert.equal(doc.getElementById('modal-paste').hidden, true);
    assert.equal(doc.getElementById('term-shell').hasAttribute('inert'), false);
    assert.deepEqual(adapters[0].pasteCalls, [multiText]);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore]), {
      type: 'userInput',
      data: `\x1b[200~${multiText}\x1b[201~`,
    });

    // When bracketed paste mode is off, adapter.paste() delivers the raw text directly.
    adapters[0].bracketedPaste = false;
    const rawMulti = firePaste(multiText);
    assert.equal(rawMulti.defaultPrevented, true);
    assert.equal(doc.getElementById('modal-paste').hidden, true);
    assert.deepEqual(adapters[0].pasteCalls, [multiText, multiText]);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore + 1]), { type: 'userInput', data: multiText });
  } finally {
    page.close();
  }
});

// Bug it catches (#3835, D1): pasting a PNG image (keyboard or touch Paste) did not POST raw bytes to
// /api/terms/<id>/image, did not paste the returned path plus a space, or swallowed error notices on 409/network.
test('pasting a PNG image uploads to /api/terms/<id>/image and pastes the returned path plus a space; errors show notice', async () => {
  const sessions = [{ id: 's-img', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const savedPath = '/tmp/conveyor-term-images/s-img/20261220T120000Z-1.png';
  let imageReply = () => jsonResp({ path: savedPath });
  const pngBlob = new Blob([new Uint8Array([137, 80, 78, 71])], { type: 'image/png' });
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    clipboard: {
      read: async () => [{ types: ['image/png'], getType: async () => pngBlob }],
      readText: async () => { throw new Error('should not call readText when image is present'); },
    },
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && opts.method === 'POST') {
        return jsonResp({ ticket: 'tok-img', sessionId: 's-img', expiresIn: 15 });
      }
      if (url === '/api/terms/s-img/image' && opts.method === 'POST') {
        return imageReply(opts);
      }
      throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
    },
  });
  try {
    const { doc, calls, sockets, adapters, w } = page;
    doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();
    sockets[0].open();
    const sentBefore = sockets[0].sent.length;
    const panes = doc.getElementById('panes');

    const imgEv = new w.Event('paste', { bubbles: true, cancelable: true });
    imgEv.clipboardData = {
      items: [{ type: 'image/png', getAsFile: () => pngBlob }],
      getData: () => '',
    };
    panes.dispatchEvent(imgEv);
    await settle();
    await settle();

    assert.equal(imgEv.defaultPrevented, true);
    const posts = calls.filter((c) => c.url === '/api/terms/s-img/image');
    assert.equal(posts.length, 1);
    assert.equal(posts[0].opts.method, 'POST');
    assert.equal(posts[0].opts.headers['Content-Type'], 'image/png');
    assert.equal(posts[0].opts.body, pngBlob);
    assert.deepEqual(adapters[0].pasteCalls, [`${savedPath} `]);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore]), {
      type: 'userInput',
      data: `\x1b[200~${savedPath} \x1b[201~`,
    });

    // Touch Paste reads image from navigator.clipboard.read() and uploads/pastes the same way.
    doc.querySelector('.touch-key[data-touch-key="Paste"]').click();
    await settle();
    await settle();
    assert.equal(calls.filter((c) => c.url === '/api/terms/s-img/image').length, 2);
    assert.deepEqual(adapters[0].pasteCalls, [`${savedPath} `, `${savedPath} `]);

    // Server 409/network errors show the notice and paste nothing.
    const notice = doc.getElementById('term-notice');
    imageReply = () => jsonResp('Image paste works in sessions on this machine only.', 409);
    const remoteEv = new w.Event('paste', { bubbles: true, cancelable: true });
    remoteEv.clipboardData = { items: [{ type: 'image/png', getAsFile: () => pngBlob }], getData: () => '' };
    panes.dispatchEvent(remoteEv);
    await settle();
    await settle();
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, 'Image paste works in sessions on this machine only.');
    assert.equal(adapters[0].pasteCalls.length, 2);

    imageReply = () => { throw new Error('network down'); };
    const netEv = new w.Event('paste', { bubbles: true, cancelable: true });
    netEv.clipboardData = { items: [{ type: 'image/png', getAsFile: () => pngBlob }], getData: () => '' };
    panes.dispatchEvent(netEv);
    await settle();
    await settle();
    assert.equal(notice.textContent, 'network down');
    assert.equal(adapters[0].pasteCalls.length, 2);

    // Safari can expose native images only in files and links only in text/uri-list.
    imageReply = () => jsonResp({ path: savedPath });
    Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: undefined });
    const link = 'https://example.com/path';
    for (const target of [panes, doc.getElementById('paste-input')]) {
      for (const [data, expected] of [
        [{ files: [pngBlob] }, `${savedPath} `],
        [{ getData: type => type === 'text/uri-list' ? `# link\r\n${link}\r\n` : '' }, link],
      ]) {
        if (target !== panes) {
          doc.querySelector('.touch-key[data-touch-key="Paste"]').click();
          await settle();
          assert.equal(doc.getElementById('modal-paste').hidden, false);
        }
        const before = adapters[0].pasteCalls.length;
        const ev = new w.Event('paste', { bubbles: true, cancelable: true });
        ev.clipboardData = data;
        target.dispatchEvent(ev);
        await settle();
        assert.equal(ev.defaultPrevented, true);
        assert.equal(doc.getElementById('modal-paste').hidden, true);
        assert.deepEqual(adapters[0].pasteCalls.slice(before), [expected]);
      }
    }
  } finally {
    page.close();
  }
});

// Bug it catches (#3835, D2; #3945, D1): plain-text paste triggered an image POST, or touch Paste read the
// clipboard twice (calling readText() after read()) instead of pasting text/plain from the single read() result.
test('plain-text paste with clipboardData.items makes no image POST and keeps text paste behavior', async () => {
  const sessions = [{ id: 's-txt', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  let readCalls = 0;
  let readTextCalls = 0;
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    clipboard: {
      read: async () => {
        readCalls += 1;
        return [{ types: ['text/plain'], getType: async (t) => (t === 'text/plain' ? new Blob(['touch text'], { type: 'text/plain' }) : null) }];
      },
      readText: async () => {
        readTextCalls += 1;
        throw new Error('readText must not be called when read exists');
      },
    },
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && opts.method === 'POST') {
        return jsonResp({ ticket: 'tok-txt', sessionId: 's-txt', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
    },
  });
  try {
    const { doc, calls, sockets, adapters, w } = page;
    doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();
    sockets[0].open();
    const panes = doc.getElementById('panes');

    const singleEv = new w.Event('paste', { bubbles: true, cancelable: true });
    singleEv.clipboardData = {
      items: [{ type: 'text/plain', getAsFile: () => null }],
      getData: (t) => (t === 'text/plain' ? 'echo hi' : ''),
    };
    panes.dispatchEvent(singleEv);
    assert.equal(singleEv.defaultPrevented, false);
    assert.deepEqual(adapters[0].pasteCalls, []);

    const multiText = 'line1\nline2';
    const multiEv = new w.Event('paste', { bubbles: true, cancelable: true });
    multiEv.clipboardData = {
      items: [{ type: 'text/plain', getAsFile: () => null }],
      getData: (t) => (t === 'text/plain' ? multiText : ''),
    };
    panes.dispatchEvent(multiEv);
    assert.equal(multiEv.defaultPrevented, true);
    assert.deepEqual(adapters[0].pasteCalls, [multiText]);

    // Touch Paste pastes text/plain from the single read() answer without calling readText().
    doc.querySelector('.touch-key[data-touch-key="Paste"]').click();
    await settle();
    await settle();
    assert.deepEqual(adapters[0].pasteCalls, [multiText, 'touch text']);
    assert.equal(readCalls, 1);
    assert.equal(readTextCalls, 0);
    assert.equal(calls.filter((c) => c.url.endsWith('/image')).length, 0);
  } finally {
    page.close();
  }
});

// Empty reads stranded touch users on a notice with no editable field for native Paste.
test('touch Paste opens a focused box on failed or empty reads and tries all representations in one read', async () => {
  const sessions = [{ id: 's-clip', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  let readTextCalls = 0;
  let clip = {
    read: async () => { throw new Error('denied'); },
    readText: async () => {
      readTextCalls += 1;
      return 'should not run';
    },
  };
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    clipboard: clip,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && opts.method === 'POST') {
        return jsonResp({ ticket: 'tok-clip', sessionId: 's-clip', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
    },
  });
  try {
    const { doc, sockets, adapters, w } = page;
    const setClip = (next) => {
      clip = next;
      Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: clip });
    };
    const clickPaste = async () => {
      doc.querySelector('.touch-key[data-touch-key="Paste"]').click();
      await settle();
      await settle();
    };
    doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();
    sockets[0].open();
    // D4: read() rejects -> paste box opens with reason, readText() not called.
    await clickPaste();
    assert.equal(doc.getElementById('modal-paste').hidden, false);
    assert.equal(doc.getElementById('paste-reason').textContent, 'Reason: Error: denied');
    assert.equal(readTextCalls, 0);
    assert.deepEqual(adapters[0].pasteCalls, []);
    doc.getElementById('paste-cancel').click();

    const item = (type, value) => ({
      types: [type],
      getType: async raw => raw === type ? new Blob([value]) : null,
    });
    const empty = item('text/plain', '');
    const links = item('Text/URI-List; charset=utf-8', '# links\r\nhttps://example.com/a\r\n\r\nhttps://example.com/b');
    const plain = item('text/plain', 'plain');
    // A bad representation must not hide usable text, even on the same item.
    const mixed = {
      types: ['image/png', 'text/plain'],
      async getType(type) {
        if (type === 'image/png') throw new Error('unavailable');
        return new Blob(['after rejection']);
      },
    };
    // When every representation fails, show the first error instead of reporting an empty clipboard.
    const denied = {
      types: ['image/png', 'text/plain'],
      async getType(type) {
        if (type === 'image/png') throw new w.DOMException('denied', 'NotAllowedError');
        return { text: async () => { throw new Error('unreadable'); } };
      },
    };
    for (const [items, expected, reason = 'the browser gave no text or image to paste'] of [
      [[denied], null, 'NotAllowedError: denied'],
      [[], null],
      [[empty], null],
      [[item('text/html', '<b>unsupported</b>')], null],
      [[item('text/plain;charset=utf-8', 'parameterized')], 'parameterized'],
      [[empty, links], 'https://example.com/a\nhttps://example.com/b'],
      [[empty, links, plain], 'plain'],
      [[item('image/png', ''), plain], 'plain'],
      [[mixed], 'after rejection'],
    ]) {
      let reads = 0;
      setClip({ read: async () => { reads += 1; return items; }, readText: clip.readText });
      await clickPaste();
      assert.equal(reads, 1);
      assert.equal(readTextCalls, 0);
      assert.equal(doc.getElementById('modal-paste').hidden, expected !== null);
      if (expected === null) {
        assert.equal(doc.activeElement, doc.getElementById('paste-input'));
        assert.equal(doc.getElementById('paste-reason').textContent, `Reason: ${reason}`);
        doc.getElementById('paste-cancel').click();
      }
      assert.deepEqual(adapters[0].pasteCalls.splice(0), expected === null ? [] : [expected]);
    }

    // D3: no read method -> readText() pastes text.
    setClip({ readText: async () => 'fallback text' });
    await clickPaste();
    assert.deepEqual(adapters[0].pasteCalls, ['fallback text']);
  } finally {
    page.close();
  }
});

// Bug it catches (#3709, D3; #3731): End session failed to POST /api/terms/kill or close the tab, Disconnect killed
// the session, ws close failed to show Reconnect or Unlock, or the removed takeover lockout banner reappeared.
test('End modal separates Disconnect from End session, and ws close updates banners for Reconnect without takeover lockout', async () => {
  const sessions = [{ id: 's-e', kind: 'shell-local', repo: 'api', label: 'Foreman · api' }];
  let ticketCalls = 0;
  let killBody = null;
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      ticketCalls += 1;
      assert.deepEqual(JSON.parse(opts.body), { sessionId: 's-e' });
      return jsonResp({ ticket: `tok-${ticketCalls}`, sessionId: 's-e', expiresIn: 15 });
    }
    if (url === '/api/terms/kill' && opts.method === 'POST') {
      killBody = JSON.parse(opts.body);
      return jsonResp({ killed: true, sessionId: 's-e' });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, sockets, adapters } = page;
    assert.equal(doc.getElementById('banner-takeover'), null);
    assert.equal(doc.getElementById('btn-take-control'), null);

    doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(doc.getElementById('banner-disc').hidden, true);

    // End modal -> Disconnect keeps tab open, does not call /api/terms/kill, shows Reconnect.
    doc.getElementById('btn-sbar-end').click();
    assert.equal(doc.getElementById('modal-end').hidden, false);
    assert.equal(doc.getElementById('end-title').textContent, 'End Foreman · api?');
    doc.getElementById('end-disconnect').click();
    assert.equal(killBody, null);
    assert.equal(doc.querySelectorAll('#tab-list .gtab').length, 1);
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.equal(doc.getElementById('btn-reconnect').hidden, false);
    assert.equal(doc.getElementById('btn-unlock-reconnect').hidden, true);

    // Reconnect sends only { sessionId } and hides Disconnected banner on ws open.
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    sockets[1].open();
    assert.equal(doc.getElementById('banner-disc').hidden, true);

    // ws closes with 1008 (grant revoked) -> shows Unlock to reconnect.
    sockets[1].close(1008, 'terminal grant invalid');
    assert.equal(doc.getElementById('sbar-lock').textContent, 'Locked');
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.equal(doc.getElementById('btn-reconnect').hidden, true);
    assert.equal(doc.getElementById('btn-unlock-reconnect').hidden, false);

    // End session calls /api/terms/kill, disposes adapter, and closes tab.
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    assert.deepEqual(killBody, { sessionId: 's-e' });
    assert.equal(doc.querySelectorAll('#tab-list .gtab').length, 0);
    assert.equal(doc.querySelectorAll('#srail-list .sitem').length, 0);
    assert.equal(adapters[0].disposed, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#3731): opening the same session in two windows locked one out with Take control, or closing one
// window disconnected or stopped input in the other window.
test('two /terminal windows attach concurrently to one session and closing one leaves the other live and writable', async () => {
  const sessions = [{ id: 's-shared', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  let ticketSeq = 0;
  const makeFetch = () => (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      assert.deepEqual(JSON.parse(opts.body), { sessionId: 's-shared' });
      ticketSeq += 1;
      return jsonResp({ ticket: `tok-${ticketSeq}`, sessionId: 's-shared', expiresIn: 15 });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  };
  const win1 = await bootPage('https://localhost:8443/terminal', makeFetch());
  const win2 = await bootPage('https://localhost:8443/terminal', makeFetch());
  try {
    assert.equal(win1.doc.getElementById('banner-takeover'), null);
    assert.equal(win2.doc.getElementById('banner-takeover'), null);
    assert.equal(win1.doc.getElementById('btn-take-control'), null);
    assert.equal(win2.doc.getElementById('btn-take-control'), null);

    win1.doc.querySelector('#srail-list .sitem').click();
    win2.doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();
    assert.equal(win1.sockets.length, 1);
    assert.equal(win2.sockets.length, 1);
    assert.notEqual(win1.sockets[0].protocols[1], win2.sockets[0].protocols[1]);
    win1.sockets[0].open();
    win2.sockets[0].open();

    win1.adapters[0].emitInput('from-one\r');
    win2.adapters[0].emitInput('from-two\r');
    assert.deepEqual(JSON.parse(win1.sockets[0].sent.at(-1)), { type: 'userInput', data: 'from-one\r' });
    assert.deepEqual(JSON.parse(win2.sockets[0].sent.at(-1)), { type: 'userInput', data: 'from-two\r' });

    // Closing window 1 leaves window 2 connected, without Disconnected banner, and still writable.
    win1.w.dispatchEvent(new win1.w.Event('pagehide'));
    assert.equal(win1.sockets[0].readyState, 3);
    assert.equal(win2.sockets[0].readyState, 1);
    assert.equal(win2.doc.getElementById('banner-disc').hidden, true);
    win2.adapters[0].emitInput('after-close\r');
    assert.deepEqual(JSON.parse(win2.sockets[0].sent.at(-1)), { type: 'userInput', data: 'after-close\r' });
    win2.sockets[0].receive(new TextEncoder().encode('OK_TWO').buffer);
    assert.deepEqual(win2.adapters[0].writes, ['OK_TWO']);
  } finally {
    win1.close();
    win2.close();
  }
});

// Bug it catches (#3710): /terminal?open=foreman&repo=<repo> failed to parse query format, auto-spawned on load,
// hid "Running in another terminal" for external Foremen, or submitted shell-local instead of foreman + cli.
test('?open=foreman&repo= preselects without spawning, shows external Foreman notice, and posts foreman cli', async () => {
  const targets = [
    { kind: 'shell-local', repo: 'web', label: 'web shell' },
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
  ];
  const foremen = [
    { repo: 'api', projects: ['api'], group: false, external: true, managed: false, sessionId: null },
    { repo: 'web', projects: ['web'], group: false, external: false, managed: false, sessionId: null },
  ];
  const created = { id: 's-fm', kind: 'foreman', repo: 'api', cli: 'codex', external: true, label: 'api foreman (codex)' };
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal?open=foreman&repo=api', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen });
    }
    if (url === '/api/terms' && opts.method === 'POST') {
      const body = JSON.parse(opts.body);
      posted.push(body);
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return jsonResp({ ticket: 'tok-fm' });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, w } = page;
    assert.deepEqual(posted, [], 'deep link must not auto-spawn POST /api/terms on load');
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-project').value, 'api');
    assert.equal(doc.getElementById('new-cli').value, 'claude');
    assert.equal(doc.getElementById('new-cli-note').hidden, false);
    assert.match(doc.getElementById('new-cli-note').textContent, /Running in another terminal/);
    // Bug (E2, #3758): + New terminal promised an interactive takeover prompt even though non-takeover starts return 409.
    assert.match(doc.getElementById('new-cli-note').textContent, /Take over in the session rail/);
    assert.doesNotMatch(doc.getElementById('new-cli-note').textContent, /takeover prompt/i);
    assert.match(doc.getElementById('srail-list').textContent, /Running in another terminal/);

    // Switching to web clears the external-terminal warning; switching back restores it.
    doc.getElementById('new-project').value = 'web';
    doc.getElementById('new-project').dispatchEvent(new w.Event('change'));
    assert.doesNotMatch(doc.getElementById('new-cli-note').textContent, /Running in another terminal/);
    doc.getElementById('new-project').value = 'api';
    doc.getElementById('new-project').dispatchEvent(new w.Event('change'));
    assert.match(doc.getElementById('new-cli-note').textContent, /Running in another terminal/);

    doc.getElementById('new-cli').value = 'codex';
    doc.getElementById('new-cli').dispatchEvent(new w.Event('change'));
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.deepEqual(posted, [{ kind: 'foreman', repo: 'api', cli: 'codex' }]);
    assert.match(doc.getElementById('term-notice').textContent, /Running in another terminal/);
  } finally {
    page.close();
  }
});

// Bugs it catches (#4811): the Foreman started from a blocked card is not told the card; another project's Foreman is
// told it; a second Foreman is started while one runs; a card id in the address that is none reaches the host.
const FM_CARD = 'c20270101T000000-api-13';
for (const [name, card, live] of [['starts with that card', FM_CARD, false], ['opens the one that runs', FM_CARD, true], ['drops a card id that is none', '../x', false]]) {
  test(`open=foreman with a card: the Foreman ${name}`, async () => {
    const running = { id: 's-live', kind: 'foreman', repo: 'api', cli: 'claude', label: 'api foreman' };
    const targets = [{ kind: 'shell-local', repo: 'web', label: 'web' }, { kind: 'shell-local', repo: 'api', label: 'api' }];
    const foremen = live ? [{ repo: 'api', projects: ['api'], group: false, external: false, managed: true, sessionId: running.id }] : [];
    const posted = [];
    const page = await bootPage(`https://localhost:8443/terminal?open=foreman&repo=api&card=${encodeURIComponent(card)}`, (url, opts) => {
      if (url === '/api/terms' && opts.method === 'POST') { posted.push(JSON.parse(opts.body)); return jsonResp({ ...running, repo: posted.at(-1).repo }, 201); }
      if (url === '/api/terms') return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: live ? [running] : [], targets, foremen });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tok-fm' });
      throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
    });
    try {
      const { doc, w } = page, dialog = doc.getElementById('modal-new');
      assert.equal(dialog.hidden, live);
      assert.deepEqual(posted, [], 'the link alone starts nothing');
      if (live) { assert.match(doc.querySelector('#tab-list .gtab.active .gtab-sel').title, /api foreman/); return; }
      const note = doc.getElementById('new-cli-note'), project = doc.getElementById('new-project');
      assert.equal(note.textContent.includes(`The Foreman looks at card ${FM_CARD} first`), card === FM_CARD);
      project.value = 'web'; project.dispatchEvent(new w.Event('change'));
      assert.doesNotMatch(note.textContent, /looks at card/, 'the card is of the project api');
      project.value = 'api'; project.dispatchEvent(new w.Event('change'));
      findButton(doc, 'Start terminal').click();
      await settle(); await settle();
      assert.deepEqual(posted, [{ kind: 'foreman', repo: 'api', cli: 'claude', ...(card === FM_CARD ? { card } : {}) }]);
    } finally {
      page.close();
    }
  });
}

// Bugs it catches (#4811): with the Foreman in a terminal outside the Board, its link offered to start a second one, or
// to replace that session with a new one here.
test('open=foreman with a card: a Foreman in another terminal stays there, and the page says where it is', async () => {
  const page = await bootPage(`https://localhost:8443/terminal?open=foreman&repo=api&card=${FM_CARD}`, (url, opts) => {
    assert.ok(url !== '/api/terms' || opts.method !== 'POST', 'the link starts or takes over a session');
    if (url === '/api/terms') return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets: [{ kind: 'shell-local', repo: 'api', label: 'api' }],
      foremen: [{ repo: 'api', projects: ['api'], group: false, external: true, managed: false, sessionId: null }] });
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc } = page, notice = doc.getElementById('term-notice');
    assert.deepEqual([doc.getElementById('modal-new').hidden, doc.getElementById('modal-takeover').hidden, notice.hidden], [true, true, false]);
    assert.match(notice.textContent, new RegExp(`The Foreman of api runs in another terminal.*card ${FM_CARD}.*Take over in the session rail`));
  } finally {
    page.close();
  }
});

// Bug it catches (#4811): after Take over moved that Foreman here, or after it stopped, the notice still says that it
// runs in another terminal.
for (const end of ['Take over moves it here', 'a refresh finds it stopped']) {
  test(`The notice of a Foreman in another terminal closes when ${end}`, async () => {
    const taken = { id: 's-taken', kind: 'foreman', repo: 'api', cli: 'claude', label: 'api foreman' };
    let foremen = [{ repo: 'api', projects: ['api'], group: false, external: true, managed: false, sessionId: null }];
    const page = await bootPage(`https://localhost:8443/terminal?open=foreman&repo=api&card=${FM_CARD}`, (url, opts) => {
      if (url === '/api/terms' && opts.method === 'POST') return jsonResp(taken, 201);
      if (url === '/api/terms') return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets: [{ kind: 'shell-local', repo: 'api', label: 'api' }], foremen });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tok-fm' });
      throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
    });
    try {
      const { doc, w, sockets } = page, notice = doc.getElementById('term-notice');
      let now = 0;
      w.performance.now = () => { now += 5000; return now; }; // the page reads again one time a second at most
      const refresh = async () => { w.dispatchEvent(new w.Event('focus')); await settle(); await settle(); };
      assert.equal(notice.hidden, false);
      if (end.startsWith('Take over')) {
        doc.querySelector('.srail-ext .srail-ext-btn[data-repo="api"]').click();
        doc.getElementById('takeover-submit').click();
        await settle(); await settle();
        sockets[0].open();
      } else {
        await refresh();
        assert.equal(notice.hidden, false, 'it stays while that Foreman runs there');
        foremen = [];
        await refresh();
      }
      assert.equal(notice.hidden, true, notice.textContent);
    } finally {
      page.close();
    }
  });
}

// Bug it catches (F1, #3710 follow-up): showNotice('') restored stale external notice from state.sessions[].external
// on WebSocket open, reconnect, or switching to another tab and back after takeover.
test('external Foreman notice clears on open, tab switch back, and reconnect instead of sticking', async () => {
  const existing = { id: 's-web', kind: 'shell-local', repo: 'web', label: 'web shell' };
  const foremen = [
    { repo: 'api', projects: ['api'], group: false, external: true, managed: false, sessionId: null },
  ];
  const created = { id: 's-fm', kind: 'foreman', repo: 'api', cli: 'codex', external: true, label: 'api foreman (codex)' };
  const sessions = [existing];
  const page = await bootPage('https://localhost:8443/terminal?open=foreman&repo=api', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [], foremen });
    }
    if (url === '/api/terms' && opts.method === 'POST') {
      sessions.push(created);
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') return jsonResp({ ticket: 'tok-fm' });
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, sockets } = page;
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.match(doc.getElementById('term-notice').textContent, /Running in another terminal/);

    // WebSocket open clears the launch-time notice.
    sockets[0].open();
    await settle();
    assert.equal(doc.getElementById('term-notice').hidden, true);
    assert.equal(doc.getElementById('term-notice').textContent, '');

    // Switching to another tab and back must not restore the stale notice.
    doc.querySelector('#tab-list .gtab[data-session-id="s-web"]').click();
    await settle();
    await settle();
    doc.querySelector('#tab-list .gtab[data-session-id="s-fm"]').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('term-notice').hidden, true);
    assert.equal(doc.getElementById('term-notice').textContent, '');

    // Disconnecting and reconnecting must not restore the stale notice.
    sockets[0].close(1006, 'lost');
    await settle();
    assert.equal(doc.getElementById('term-notice').hidden, true);
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('term-notice').hidden, true);
    assert.equal(doc.getElementById('term-notice').textContent, '');
  } finally {
    page.close();
  }
});

// Bug it catches (F2, #3710 follow-up): invalid foreman.groups error returned as foremenError by GET /api/terms
// was ignored by /terminal instead of being shown in #term-notice.
test('GET /api/terms foremenError displays in notice banner and stays across tab switches', async () => {
  const errMsg = 'conveyor/host.json foreman.groups must name each project once at most';
  const existing = { id: 's-web', kind: 'shell-local', repo: 'web', label: 'web shell' };
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [existing], targets: [], foremen: [], foremenError: errMsg });
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') return jsonResp({ ticket: 'tok-web' });
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc } = page;
    assert.equal(doc.getElementById('term-notice').hidden, false);
    assert.equal(doc.getElementById('term-notice').textContent, errMsg);
    doc.querySelector('#tab-list .gtab[data-session-id="s-web"]').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('term-notice').hidden, false);
    assert.equal(doc.getElementById('term-notice').textContent, errMsg);
  } finally {
    page.close();
  }
});

// Bug it catches (#3711): /terminal?open=lane-fast&repo=<repo> submitted foreman or shell-local instead of lane-fast.
test('?open=lane-fast&repo= preselects without spawning and posts lane-fast with selected cli', async () => {
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const created = { id: 's-lf', kind: 'lane-fast', repo: 'api', cli: 'codex', label: 'api fast lane (codex)' };
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal?open=lane-fast&repo=api', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [] });
    }
    if (url === '/api/terms' && opts.method === 'POST') {
      posted.push(JSON.parse(opts.body));
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return jsonResp({ ticket: 'tok-lf' });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc } = page;
    assert.deepEqual(posted, [], 'deep link must not auto-spawn on load');
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-project').value, 'api');
    assert.equal(doc.getElementById('new-session').value, 'lane-fast');
    assert.equal(doc.getElementById('new-cli-row').hidden, false);
    assert.equal(doc.getElementById('new-where-row').hidden, true);
    assert.equal(doc.getElementById('new-cli').value, 'codex');
    assert.deepEqual([...doc.getElementById('new-cli').options].map((o) => o.value), ['claude', 'codex', 'opencode', 'antigravity']);
    assert.match(doc.getElementById('new-choice-desc').textContent, /Fast lane worktree/);
    assert.equal(doc.getElementById('new-cli-note').hidden, true);
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.deepEqual(posted, [{ kind: 'lane-fast', repo: 'api', cli: 'codex' }]);
  } finally {
    page.close();
  }
});

// Bug it catches (#3713, #4551 slice 3): New terminal modal kept #new-where-host hidden and disabled even when
// GET /api/terms returned a shell-host target, failed to map ?open=shell-host to Session: Shell + Where, or showed a second box.
test('?open=shell-host&repo= selects Shell and Build host (SSH), hides second box, and posts shell-host', async () => {
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
    { kind: 'shell-host', repo: 'api', label: 'api (buildbox shell)' },
  ];
  const created = { id: 'host-ct-0123456789ab', kind: 'shell-host', repo: 'api', host: 'buildbox', label: 'api (buildbox shell)' };
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal?open=shell-host&repo=api', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [] });
    }
    if (url === '/api/terms' && opts.method === 'POST') {
      posted.push(JSON.parse(opts.body));
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return jsonResp({ ticket: 'tok-sh' });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, w } = page;
    const whereSel = doc.getElementById('new-where');
    const hostOpt = doc.getElementById('new-where-host');
    assert.deepEqual(posted, [], 'deep link must not auto-spawn on load');
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-session').value, 'shell');
    assert.equal(doc.getElementById('new-cli-row').hidden, true);
    assert.equal(doc.getElementById('new-where-row').hidden, false);
    assert.equal(hostOpt.hidden, false);
    assert.equal(hostOpt.disabled, false);
    assert.equal(doc.getElementById('new-project').value, 'api');
    assert.equal(whereSel.value, 'shell-host');
    assert.equal(doc.getElementById('new-choice-title').textContent, 'Shell · Build host (SSH)');
    assert.match(doc.getElementById('new-choice-desc').textContent, /isolated SSH shell/i);
    assert.equal(doc.getElementById('new-cli-note').hidden, true);

    whereSel.value = 'shell-local';
    whereSel.dispatchEvent(new w.Event('change'));
    assert.equal(doc.getElementById('new-choice-title').textContent, 'Shell · This machine');
    assert.equal(doc.getElementById('new-cli-note').hidden, true);
    whereSel.value = 'shell-host';
    whereSel.dispatchEvent(new w.Event('change'));
    assert.equal(doc.getElementById('new-choice-title').textContent, 'Shell · Build host (SSH)');
    assert.equal(doc.getElementById('new-cli-note').hidden, true);

    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.deepEqual(posted, [{ kind: 'shell-host', repo: 'api' }]);
  } finally {
    page.close();
  }
});

// Bug it catches (#3713, #4551 slice 3): single-machine installs with no shell-host target exposed Build host (SSH),
// or lane-fast modal showed Where or shell options in CLI.
test('Build host (SSH) stays hidden and disabled without a shell-host target and Where stays hidden in lane-fast modal', async () => {
  const localOnly = await bootPage('https://localhost:8443/terminal?open=shell-host&repo=api', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets: [{ kind: 'shell-local', repo: 'api', label: 'api shell' }],
        foremen: [],
      });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc } = localOnly;
    const hostOpt = doc.getElementById('new-where-host');
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-session').value, 'shell');
    assert.equal(hostOpt.hidden, true);
    assert.equal(hostOpt.disabled, true);
    assert.equal(doc.getElementById('new-where').value, 'shell-local');
  } finally {
    localOnly.close();
  }

  const laneFast = await bootPage('https://localhost:8443/terminal?open=lane-fast&repo=api', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets: [{ kind: 'shell-host', repo: 'api', label: 'api (buildbox shell)' }],
        foremen: [],
      });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc } = laneFast;
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-where-row').hidden, true);
    assert.equal(doc.getElementById('new-where').disabled, true);
    assert.equal(doc.getElementById('new-cli').value, 'codex');
    assert.deepEqual([...doc.getElementById('new-cli').options].map((o) => o.value), ['claude', 'codex', 'opencode', 'antigravity']);
  } finally {
    laneFast.close();
  }
});

// Bug it catches (#3853): /terminal?open=lane-research&repo=<repo> hid/disabled other CLIs, failed to preselect
// lanes.research.cli, told users to edit .conveyor/project.json, left shell options enabled, or enabled unconfigured repos.
test('?open=lane-research&repo= selects lanes.research.cli first, enables all four CLIs, disables unconfigured repos, and posts lane-research', async () => {
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
    { kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const created = { id: 's-lr', kind: 'lane-research', repo: 'api', cli: 'codex', label: 'api research lane (codex)' };
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal?open=lane-research&repo=api', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({
        mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [],
        researchClis: { api: 'codex' },
        models: { api: { claude: ['cl-1'], codex: ['cx-1'], opencode: [], antigravity: [] } },
      });
    }
    if (url === '/api/terms' && opts.method === 'POST') {
      posted.push(JSON.parse(opts.body));
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return jsonResp({ ticket: 'tok-lr' });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, w } = page;
    assert.deepEqual(posted, [], 'deep link must not auto-spawn on load');
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-project').value, 'api');
    const cliSel = doc.getElementById('new-cli');
    assert.equal(cliSel.value, 'codex');
    assert.equal(cliSel.disabled, false);
    const noteEl = doc.getElementById('new-cli-note');
    assert.equal(noteEl.hidden, true);
    assert.match(doc.getElementById('new-choice-desc').textContent, /Research lane with Codex/i);
    assert.deepEqual([...cliSel.options].map((o) => o.value), ['claude', 'codex', 'opencode', 'antigravity']);

    // Switching to a project without lanes.research disables submit and CLI select.
    const projSel = doc.getElementById('new-project');
    projSel.value = 'web';
    projSel.dispatchEvent(new w.Event('change'));
    assert.equal(cliSel.disabled, true);
    assert.equal(doc.getElementById('new-submit').disabled, true);
    assert.match(doc.getElementById('new-choice-title').textContent, /not configured/i);
    assert.equal(noteEl.hidden, true);

    // Switching back to api restores codex and submits lane-research.
    projSel.value = 'api';
    projSel.dispatchEvent(new w.Event('change'));
    assert.equal(cliSel.value, 'codex');
    assert.equal(doc.getElementById('new-submit').disabled, false);
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.deepEqual(posted, [{ kind: 'lane-research', repo: 'api', cli: 'codex', model: 'cx-1' }]);

    // Opening New terminal normally keeps CLI to agent choices; Shell offers only This machine for local targets.
    doc.getElementById('btn-new').click();
    assert.equal(cliSel.disabled, false);
    assert.deepEqual([...cliSel.options].map((o) => o.value), ['claude', 'codex', 'opencode', 'antigravity']);
    doc.getElementById('new-session').value = 'shell';
    doc.getElementById('new-session').dispatchEvent(new w.Event('change'));
    assert.equal(doc.getElementById('new-where-local').disabled, false);
    assert.equal(doc.getElementById('new-where-local').hidden, false);
    assert.equal(doc.getElementById('new-where-host').disabled, true);
    assert.equal(doc.getElementById('new-where-host').hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#3712, E3): /terminal?open=research&repo=<repo> mapped to claude without setting
// newKind='lane-research', so submitting posted {kind:'foreman'} instead of {kind:'lane-research'}.
test('?open=research&repo= alias resolves to lane-research and uses lanes.research.cli', async () => {
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const created = { id: 's-lra', kind: 'lane-research', repo: 'api', cli: 'opencode', label: 'api research lane (opencode)' };
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal?open=research&repo=api', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({
        mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [],
        researchClis: { api: 'opencode' },
        models: { api: { opencode: ['opencode:p/m'] } },
      });
    }
    if (url === '/api/terms' && opts.method === 'POST') {
      posted.push(JSON.parse(opts.body));
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && opts.method === 'POST') {
      return jsonResp({ ticket: 'tok-lra' });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc } = page;
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-project').value, 'api');
    assert.equal(doc.getElementById('new-cli').value, 'opencode');
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.deepEqual(posted, [{ kind: 'lane-research', repo: 'api', cli: 'opencode', model: 'opencode:p/m' }]);
  } finally {
    page.close();
  }
});

// Bug it catches (#3728): disabled /terminal showed a CLI-only dead end for admins, failed to send {mode:'local'}
// or refresh /api/terms, or failed to revoke open tabs when switching from local to off.
test('admin transitions disabled -> local -> unlocked -> off via policy modal without manual reload', async () => {
  let mode = 'off';
  let enrolled = false;
  let unlocked = false;
  const posted = [];
  const sessions = [{ id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return unlocked
        ? jsonResp({ mode, enrolled, unlocked: true, sessions: [...sessions], targets: [] })
        : jsonResp({ mode, enrolled, unlocked: false });
    }
    if (url === '/me' && method === 'GET') {
      return jsonResp({ user: 'max', role: 'admin', mfa: true });
    }
    if (url === '/api/terms/policy' && method === 'POST') {
      const body = JSON.parse(opts.body);
      posted.push(body);
      mode = body.mode;
      enrolled = mode !== 'off';
      unlocked = false;
      return jsonResp({ mode, enrolled, owner: mode === 'off' ? null : 'max', origin: null, revoked: true });
    }
    if (url === '/api/terms/unlock' && method === 'POST') {
      unlocked = true;
      return jsonResp({ mode, enrolled, unlocked: true });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { doc, calls } = page;
    assert.equal(doc.getElementById('empty-title').textContent, 'Terminals disabled');
    assert.equal(doc.getElementById('btn-empty-policy').hidden, false);
    assert.equal(doc.getElementById('btn-lock-toggle').disabled, true);

    // Enable local mode from the disabled empty-state button.
    doc.getElementById('btn-empty-policy').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('modal-policy').hidden, false);
    assert.equal(doc.getElementById('policy-controls').hidden, false);
    assert.equal(doc.getElementById('policy-mode').value, 'off');
    assert.equal(doc.getElementById('policy-origin-row').hidden, true);
    assert.equal(doc.getElementById('policy-code-row').hidden, true);
    doc.getElementById('policy-mode').value = 'local';
    doc.getElementById('policy-mode').dispatchEvent(new page.w.Event('change'));
    doc.getElementById('policy-submit').click();
    await settle();
    await settle();
    await settle();

    assert.deepEqual(posted[0], { mode: 'local' });
    assert.equal(doc.getElementById('modal-policy').hidden, true);
    assert.equal(doc.getElementById('empty-title').textContent, 'Terminals locked');
    assert.equal(doc.getElementById('btn-empty-policy').hidden, true);
    assert.equal(doc.getElementById('btn-empty-unlock').hidden, false);
    assert.equal(doc.getElementById('btn-lock-toggle').hidden, true);
    assert.equal(doc.getElementById('btn-lock-toggle').disabled, true);

    // Unlock to get a live tab, then disable via the top-bar Policy button.
    doc.getElementById('btn-empty-unlock').click();
    assert.equal(doc.getElementById('unlock-password'), null);
    assert.equal(doc.getElementById('unlock-code-row').hidden, true);
    doc.getElementById('unlock-submit').click();
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('#tab-list .gtab').length, 1);

    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('modal-policy').hidden, false);
    assert.equal(doc.getElementById('policy-mode').value, 'local');
    doc.getElementById('policy-mode').value = 'off';
    doc.getElementById('policy-mode').dispatchEvent(new page.w.Event('change'));
    doc.getElementById('policy-submit').click();
    await settle();
    await settle();
    await settle();

    assert.deepEqual(posted[1], { mode: 'off' });
    assert.equal(doc.querySelectorAll('#tab-list .gtab').length, 0);
    assert.equal(doc.getElementById('empty-title').textContent, 'Terminals disabled');
    assert.equal(doc.getElementById('btn-empty-policy').hidden, false);
    assert.ok(calls.filter((c) => c.url === '/api/terms' && !c.opts.method).length >= 4);
  } finally {
    page.close();
  }
});

// Bug it catches (#3728, #3765 slice 2): admin-mfa form allowed submitting with mfa:false or local:true,
// skipped origin/code validation, dropped 400/401/403 server errors, persisted MFA codes in web storage,
// or failed to clear code/origin on close/save.
test('admin-mfa policy checks origin/code, surfaces 400/401/403 errors, disables local/no-MFA saves, and never stores codes', async () => {
  let me = { user: 'max', role: 'admin', mfa: false };
  let mode = 'local';
  const posted = [];
  let nextResp = () => jsonResp('invalid https origin: http://insecure.example.com', 400);
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode, enrolled: true, unlocked: false });
    }
    if (url === '/me' && method === 'GET') return jsonResp(me);
    if (url === '/users' && method === 'GET') {
      return jsonResp({ me: 'local', users: [{ user: 'max', role: 'admin', password: true }] });
    }
    if (url === '/api/terms/policy' && method === 'POST') {
      posted.push(JSON.parse(opts.body));
      return nextResp();
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    const modeSel = doc.getElementById('policy-mode');
    const originEl = doc.getElementById('policy-origin');
    const codeEl = doc.getElementById('policy-code');
    const warnEl = doc.getElementById('policy-mfa-warn');
    const errEl = doc.getElementById('policy-error');
    const submitBtn = doc.getElementById('policy-submit');

    // Named admin without MFA sees the warning and cannot submit admin-mfa.
    modeSel.value = 'admin-mfa';
    modeSel.dispatchEvent(new w.Event('change'));
    assert.equal(doc.getElementById('policy-origin-row').hidden, false);
    assert.equal(doc.getElementById('policy-code-row').hidden, false);
    assert.equal(originEl.value, 'https://localhost:8443');
    assert.equal(warnEl.hidden, false);
    assert.match(warnEl.textContent, /MFA/i);
    assert.equal(submitBtn.disabled, true);
    doc.getElementById('form-policy').dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    assert.equal(posted.length, 0);
    assert.equal(errEl.hidden, false);
    assert.match(errEl.textContent, /MFA/i);
    modeSel.value = 'local';
    modeSel.dispatchEvent(new w.Event('change'));
    assert.equal(submitBtn.disabled, false);

    // LOCAL admin sees the named-session warning and cannot submit admin-mfa.
    doc.getElementById('policy-close').click();
    me = { user: 'local', role: 'admin', local: true };
    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    modeSel.value = 'admin-mfa';
    modeSel.dispatchEvent(new w.Event('change'));
    assert.equal(warnEl.hidden, false);
    assert.match(warnEl.textContent, /named admin login session/i);
    assert.equal(submitBtn.disabled, true);
    doc.getElementById('form-policy').dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    assert.equal(posted.length, 0);
    assert.match(errEl.textContent, /named admin login session/i);
    modeSel.value = 'local';
    modeSel.dispatchEvent(new w.Event('change'));
    assert.equal(submitBtn.disabled, false);
    doc.getElementById('policy-close').click();

    // Named admin with MFA enabled can validate origin/code, surface 400/401/403, and save admin-mfa.
    me = { user: 'max', role: 'admin', mfa: true };
    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    modeSel.value = 'admin-mfa';
    modeSel.dispatchEvent(new w.Event('change'));
    assert.equal(submitBtn.disabled, false);
    assert.equal(warnEl.hidden, true);

    // Missing origin / missing code are rejected before calling the server.
    originEl.value = '';
    submitBtn.click();
    await settle();
    assert.equal(posted.length, 0);
    assert.equal(errEl.hidden, false);
    assert.match(errEl.textContent, /origin/i);

    originEl.value = 'http://insecure.example.com';
    codeEl.value = '';
    submitBtn.click();
    await settle();
    assert.equal(posted.length, 0);
    assert.match(errEl.textContent, /authenticator code/i);

    // Server 400, 401, and 403 responses surface cleanly without closing the modal.
    codeEl.value = ' 123456 ';
    submitBtn.click();
    await settle();
    assert.deepEqual(posted[0], { mode: 'admin-mfa', origin: 'http://insecure.example.com', code: '123456' });
    assert.equal(doc.getElementById('modal-policy').hidden, false);
    assert.match(errEl.textContent, /invalid https origin/i);

    originEl.value = 'https://board.example.com:8443';
    nextResp = () => jsonResp('wrong code', 401);
    submitBtn.click();
    await settle();
    assert.match(errEl.textContent, /wrong code/i);

    nextResp = () => jsonResp('admin access is required to change terminal policy', 403);
    submitBtn.click();
    await settle();
    assert.match(errEl.textContent, /admin access is required/i);

    // After the origin is removed, Python's 403 page leaked into the policy dialog.
    nextResp = () => new Response('<h1>Forbidden</h1>', { status: 403, headers: { 'Content-Type': 'text/html; charset=utf-8' } });
    submitBtn.click();
    await settle();
    assert.equal(errEl.textContent, 'The server refused the request (HTTP 403).');

    // Escape clears the authenticator code, unsaved origin, and error message.
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    assert.equal(doc.getElementById('modal-policy').hidden, true);
    assert.equal(codeEl.value, '');
    assert.equal(originEl.value, '');
    assert.equal(errEl.hidden, true);

    // Reopening defaults origin back to window.location.origin; valid save succeeds and refreshes mode.
    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    modeSel.value = 'admin-mfa';
    modeSel.dispatchEvent(new w.Event('change'));
    assert.equal(originEl.value, 'https://localhost:8443');
    originEl.value = 'https://board.example.com:8443';
    codeEl.value = '654321';
    nextResp = () => {
      mode = 'admin-mfa';
      return jsonResp({ mode: 'admin-mfa', enrolled: true, owner: 'max', origin: 'https://board.example.com:8443', revoked: true });
    };
    submitBtn.click();
    await settle();
    await settle();
    await settle();

    assert.deepEqual(posted[4], { mode: 'admin-mfa', origin: 'https://board.example.com:8443', code: '654321' });
    assert.equal(doc.getElementById('modal-policy').hidden, true);
    assert.equal(codeEl.value, '');
    assert.equal(originEl.value, '');
    assert.equal(w.localStorage.length, 0);
    assert.equal(w.sessionStorage.length, 0);
    doc.getElementById('btn-empty-unlock').click();
    assert.match(doc.getElementById('unlock-mode').value, /Remote/);
  } finally {
    page.close();
  }
});

// Bug it catches (#3728, E1): LOCAL admin on a host with two or more eligible admins had no owner field
// in the policy modal, so saving mode:'local' posted {mode:'local'} and hit 409 owner-ambiguous.
test('local admin with multiple admins picks owner for local policy and rejects empty owner', async () => {
  let mode = 'off';
  let enrolled = false;
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode, enrolled, unlocked: false });
    }
    if (url === '/me' && method === 'GET') {
      return jsonResp({ user: 'local', role: 'admin', local: true });
    }
    if (url === '/users' && method === 'GET') {
      return jsonResp({
        me: 'local',
        users: [
          { user: 'alice', role: 'admin', password: true },
          { user: 'bob', role: 'admin', password: true },
          { user: 'pending', role: 'admin', password: false },
          { user: 'ana', role: 'member', password: true },
        ],
      });
    }
    if (url === '/api/terms/policy' && method === 'POST') {
      const body = JSON.parse(opts.body);
      posted.push(body);
      mode = body.mode;
      enrolled = mode !== 'off';
      return jsonResp({ mode, enrolled, owner: body.owner || null, origin: null, revoked: true });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    doc.getElementById('btn-empty-policy').click();
    await settle();
    await settle();
    await settle();
    const modeSel = doc.getElementById('policy-mode');
    const ownerRow = doc.getElementById('policy-owner-row');
    const ownerSel = doc.getElementById('policy-owner');
    const errEl = doc.getElementById('policy-error');

    assert.equal(ownerRow.hidden, true);
    modeSel.value = 'local';
    modeSel.dispatchEvent(new w.Event('change'));
    assert.equal(ownerRow.hidden, false);
    assert.deepEqual([...ownerSel.options].map((o) => o.value), ['', 'alice', 'bob']);

    // Saving without choosing an owner is refused before calling the server.
    doc.getElementById('policy-submit').click();
    await settle();
    assert.equal(posted.length, 0);
    assert.equal(errEl.hidden, false);
    assert.match(errEl.textContent, /owner/i);

    ownerSel.value = 'bob';
    doc.getElementById('policy-submit').click();
    await settle();
    await settle();
    await settle();
    assert.deepEqual(posted[0], { mode: 'local', owner: 'bob' });
    assert.equal(doc.getElementById('modal-policy').hidden, true);
    assert.equal(doc.getElementById('empty-title').textContent, 'Terminals locked');

    // Switching back to off hides the owner field and omits owner from the payload.
    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    await settle();
    assert.equal(ownerRow.hidden, false);
    modeSel.value = 'off';
    modeSel.dispatchEvent(new w.Event('change'));
    assert.equal(ownerRow.hidden, true);
    doc.getElementById('policy-submit').click();
    await settle();
    await settle();
    await settle();
    assert.deepEqual(posted[1], { mode: 'off' });
  } finally {
    page.close();
  }
});

// Bug it catches (#3728): non-admin members exposed editable policy controls or Save button.
test('non-admin sees read-only policy notice without editable controls', async () => {
  const memberDisabled = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'off', enrolled: false, unlocked: false });
    }
    if (url === '/me' && method === 'GET') {
      return jsonResp({ user: 'ana', role: 'member', mfa: false });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { doc } = memberDisabled;
    assert.equal(doc.getElementById('empty-title').textContent, 'Terminals disabled');
    assert.equal(doc.getElementById('btn-empty-policy').hidden, true);
    assert.match(doc.getElementById('empty-text').textContent, /Only an admin can change terminal mode/i);

    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('modal-policy').hidden, false);
    assert.equal(doc.getElementById('policy-readonly').hidden, false);
    assert.match(doc.getElementById('policy-readonly').textContent, /Only an admin can change terminal mode/i);
    assert.equal(doc.getElementById('policy-controls').hidden, true);
    assert.equal(doc.getElementById('policy-submit').hidden, true);
    assert.equal(doc.getElementById('policy-cancel').hidden, true);
  } finally {
    memberDisabled.close();
  }
});

// Bug it catches (#3728): failed /me checks exposed editable policy controls or Save button.
test('failed /me shows read-only policy notice without editable controls', async () => {
  const failedMe = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'off', enrolled: false, unlocked: false });
    }
    if (url === '/me' && method === 'GET') {
      return jsonResp('server error', 500);
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { doc } = failedMe;
    assert.equal(doc.getElementById('btn-empty-policy').hidden, true);
    assert.match(doc.getElementById('empty-text').textContent, /Could not check account permissions/i);

    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('policy-readonly').hidden, false);
    assert.equal(doc.getElementById('policy-controls').hidden, true);
    assert.equal(doc.getElementById('policy-submit').hidden, true);
    assert.equal(doc.getElementById('policy-error').hidden, false);
  } finally {
    failedMe.close();
  }
});

// Bug it catches (#3735, #4557): embedded /terminal kept duplicate Board/Pulse links, lacked Pop out,
// hid #btn-pulse, auto-opened a nested /pulse iframe from saved standalone state, or failed to toggle Pulse on click.
test('embedded /terminal hides duplicate links, shows Pulse before Pop out without auto-open, and toggles Pulse on click', async () => {
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?open=foreman&repo=api',
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/me' && method === 'GET') {
        return jsonResp({ user: 'local', role: 'admin', local: true });
      }
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: false });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      w.localStorage.setItem('conveyor-terminal-pulse-1', JSON.stringify({ open: true, width: 360 }));
      Object.defineProperty(w, 'self', { configurable: true, value: {} });
    },
  });
  try {
    const { doc, calls } = page;
    assert.equal(doc.getElementById('term-shell').classList.contains('embedded'), true);
    assert.equal(doc.querySelector('.tbar .brand-mini').hidden, true);
    assert.equal(doc.querySelector('.tbar a.nav-link[href="/"]').hidden, true);
    assert.equal(doc.querySelector('.tbar a.nav-link[href="/pulse"]').hidden, true);
    const btnPulse = doc.getElementById('btn-pulse');
    const popout = doc.getElementById('btn-popout');
    const pulsePane = doc.getElementById('pulse-pane');
    assert.equal(btnPulse.hidden, false);
    assert.equal(btnPulse.nextElementSibling, popout);
    assert.equal(btnPulse.textContent.trim(), 'Pulse');
    assert.equal(btnPulse.getAttribute('aria-expanded'), 'false');
    assert.equal(btnPulse.classList.contains('on'), false);
    assert.equal(pulsePane.hidden, true, 'nested Pulse dock must not auto-open when embedded');
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
    assert.equal(calls.filter((c) => c.url === '/me').length, 0);
    assert.equal(popout.hidden, false);
    assert.equal(popout.getAttribute('href'), '/terminal?open=foreman&repo=api');
    assert.equal(popout.getAttribute('target'), '_blank');

    btnPulse.click();
    await settle();
    await settle();
    assert.equal(calls.filter((c) => c.url === '/me').length, 1);
    assert.equal(pulsePane.hidden, false);
    assert.equal(btnPulse.getAttribute('aria-expanded'), 'true');
    assert.equal(btnPulse.classList.contains('on'), true);
    assert.equal(doc.querySelector('#pulse-frame-host iframe')?.getAttribute('src'), '/pulse');

    btnPulse.click();
    await settle();
    assert.equal(pulsePane.hidden, true);
    assert.equal(btnPulse.getAttribute('aria-expanded'), 'false');
    assert.equal(btnPulse.classList.contains('on'), false);
    assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
  } finally {
    page.close();
  }
});

// Bug it catches (#3736): external Foreman rail rows lacked a Take over action, failed to show claim/Orca notes,
// sent a create without takeover: true, left the external row visible after launch, or showed a stale external notice.
test('Take over on external Foreman row confirms, posts takeover: true, hides external row, and activates session', async () => {
  const foremen = [
    { repo: 'api', projects: ['api'], group: false, external: true, managed: false, sessionId: null },
  ];
  const created = {
    id: 'ct-takeover1',
    kind: 'foreman',
    repo: 'api',
    cli: 'codex',
    external: true,
    takeover: true,
    label: 'api foreman (codex)',
    attachCommand: "tmux -S '/run/user/1000/conveyor-term/tmux.sock' attach-session -t '=ct-takeover1'",
  };
  const posted = [];
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets: [], foremen });
      }
      if (url === '/api/terms' && method === 'POST') {
        posted.push(JSON.parse(opts.body));
        return jsonResp(created, 201);
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-to' });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, w, sockets } = page;
    const takeBtn = doc.querySelector('.srail-ext .srail-ext-btn[data-repo="api"]');
    assert.ok(takeBtn, 'external Foreman row must render a Take over button');
    assert.equal(takeBtn.textContent, 'Take over');

    takeBtn.click();
    const modal = doc.getElementById('modal-takeover');
    assert.equal(modal.hidden, false);
    assert.match(modal.textContent, /transfers the active Foreman claim and waiter/i);
    assert.match(modal.textContent, /Orca structured chats are not raw PTYs/i);
    assert.match(modal.textContent, /leaves|stays untouched/i);

    const cliSel = doc.getElementById('takeover-cli');
    cliSel.value = 'codex';
    cliSel.dispatchEvent(new w.Event('change'));
    doc.getElementById('takeover-submit').click();
    await settle();
    await settle();

    assert.deepEqual(posted, [{ kind: 'foreman', repo: 'api', cli: 'codex', takeover: true }]);
    assert.equal(modal.hidden, true);
    assert.equal(doc.querySelector('.srail-ext'), null, 'external row must disappear once managed session activates');
    assert.ok(doc.querySelector('#srail-list .sitem[data-session-id="ct-takeover1"]'));
    assert.equal(doc.getElementById('term-notice').hidden, true);
    assert.equal(sockets.length, 1);
  } finally {
    page.close();
  }
});

// Bug it catches (#3736): managed sessions hid Copy attach command, failed to copy attachCommand to clipboard,
// or swallowed missing clipboard errors instead of showing the command.
test('Copy attach command copies session attachCommand and falls back to notice when clipboard is unavailable', async () => {
  const attachCmd = "tmux -S '/tmp/it'\"'\"'s sock/tmux.sock' attach-session -t '=ct-share1'";
  const sessions = [
    { id: 'ct-share1', kind: 'shell-local', repo: 'api', label: 'api shell', attachCommand: attachCmd },
    { id: 'ct-plain', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const copied = [];
  const page = await bootTerminalPage({
    clipboard: {
      async writeText(text) {
        copied.push(text);
        if (copied.length > 1) throw new Error('denied');
      },
    },
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-sh' });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc } = page;
    const btn = doc.getElementById('btn-sbar-attach');
    assert.equal(btn.hidden, true, 'hidden when no active session');

    doc.querySelector('#srail-list .sitem[data-session-id="ct-plain"]').click();
    await settle();
    await settle();
    assert.equal(btn.hidden, true, 'hidden when session lacks attachCommand');

    doc.querySelector('#srail-list .sitem[data-session-id="ct-share1"]').click();
    await settle();
    await settle();
    assert.equal(btn.hidden, false);
    assert.equal(btn.textContent, 'Copy attach command');

    btn.click();
    await settle();
    assert.deepEqual(copied, [attachCmd]);
    assert.match(doc.getElementById('term-notice').textContent, /Copied attach command/i);

    btn.click();
    await settle();
    assert.match(doc.getElementById('term-notice').textContent, /Clipboard write is unavailable/);
    assert.ok(doc.getElementById('term-notice').textContent.includes(attachCmd));
  } finally {
    page.close();
  }
});

// Bug it catches (#3742): opening an exited session showed "still running in conveyor-term", left the rail
// indistinguishable from live sessions, and showed a blank screen instead of the captured exit output.
test('dead session shows exited badge, exit banner, captured output without WS attach, and End session removes it', async () => {
  const sessions = [
    { id: 's-dead', kind: 'foreman', repo: 'api', cli: 'antigravity', label: 'api foreman', dead: true, exitStatus: 1 },
    { id: 's-live', kind: 'shell-local', repo: 'api', label: 'api shell', dead: false, exitStatus: null },
  ];
  let killBody = null;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/s-dead/history?lines=2000' && method === 'GET') {
        return jsonResp({
          lines: ['error: missing antigravity login', 'Pane is dead (status 1, Fri Dec 18 19:50:00 2026)'],
          historySize: 0,
          alternateOn: false,
        });
      }
      if (url === '/api/terms/kill' && method === 'POST') {
        killBody = JSON.parse(opts.body);
        return jsonResp({ killed: true, sessionId: 's-dead' });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets, adapters } = page;
    const deadItem = doc.querySelector('#srail-list .sitem[data-session-id="s-dead"]');
    const liveItem = doc.querySelector('#srail-list .sitem[data-session-id="s-live"]');
    assert.ok(deadItem.classList.contains('sitem-dead'));
    assert.equal(deadItem.querySelector('.chip').textContent, 'exited');
    assert.ok(deadItem.querySelector('.dot').classList.contains('dot-muted'));
    assert.equal(liveItem.querySelector('.chip'), null);

    deadItem.click();
    await settle();
    await settle();

    // No WebSocket opened for an already-exited pane; captured output is written directly with CRLF line endings.
    assert.equal(sockets.length, 0);
    assert.equal(adapters.length, 1);
    assert.deepEqual(adapters[0].writes, [
      'error: missing antigravity login\r\nPane is dead (status 1, Fri Dec 18 19:50:00 2026)',
    ]);

    const banner = doc.getElementById('banner-disc');
    assert.equal(banner.hidden, false);
    assert.match(doc.getElementById('banner-disc-text').textContent, /Session exited \(exit 1\)\./);
    assert.doesNotMatch(banner.textContent, /still running/);
    assert.equal(doc.getElementById('btn-reconnect').hidden, true);
    assert.equal(doc.getElementById('btn-unlock-reconnect').hidden, true);
    assert.equal(doc.getElementById('btn-banner-end').hidden, false);
    assert.equal(doc.getElementById('btn-banner-close').hidden, true);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Exited (1)');

    // End session calls /api/terms/kill and removes the exited session tab.
    doc.getElementById('btn-banner-end').click();
    await settle();
    assert.deepEqual(killBody, { sessionId: 's-dead' });
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-dead"]'), null);
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-dead"]'), null);
  } finally {
    page.close();
  }
});

test('a 1006 close during upload keeps the exit code reported only by the session refresh', async () => {
  const session = { id: 's-exit', kind: 'shell-local', repo: 'api' };
  const pending = Promise.withResolvers();
  const page = await bootTerminalPage({
    fetchHandler(url) {
      if (url === '/api/terms') return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [session], targets: [] });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tok' });
      if (url === '/api/terms/s-exit/upload') return pending.promise;
      if (url === '/api/terms/s-exit/history?lines=2000') return jsonResp({ lines: [], historySize: 0, alternateOn: false });
      throw new Error('Unexpected request ' + url);
    },
  });
  try {
    const { doc, w, sockets } = page;
    doc.querySelector('#srail-list [data-session-id="s-exit"] .sitem-sel').click();
    await settle();
    sockets[0].open();
    const paste = new w.Event('paste', { bubbles: true, cancelable: true });
    paste.clipboardData = { files: [new w.File(['data'], 'b.csv')] };
    doc.getElementById('panes').dispatchEvent(paste);
    const bar = doc.getElementById('term-upload-bar');
    assert.match(bar.textContent, /Uploading 1 of 1: b.csv/);
    session.dead = true;
    session.exitStatus = 1;
    sockets[0].close(1006);
    await settle();
    assert.match(doc.getElementById('banner-disc-text').textContent, /Session exited \(exit 1\)/);
    assert.match(bar.textContent, /Session exited \(exit 1\)\. Upload stops after b\.csv/);
    pending.resolve(jsonResp('Session exited', 409));
    await settle();
  } finally { page.close(); }
});

// Bug it catches (#3742): unexpected WS close on a deleted session (404) or a newly exited session kept
// showing "Disconnected. The terminal is still running in conveyor-term." with a broken Reconnect button.
test('unexpected WS close distinguishes ended sessions from newly exited sessions and renders exit output', async () => {
  let sessions = [
    { id: 's-vanish', kind: 'shell-local', repo: 'api', label: 'vanish', dead: false, exitStatus: null },
    { id: 's-exit', kind: 'shell-local', repo: 'api', label: 'exiting', dead: false, exitStatus: null },
  ];
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-ws' });
      }
      if (url === '/api/terms/s-exit/history?lines=2000' && method === 'GET') {
        return jsonResp({ lines: ['finished cleanly'], historySize: 0, alternateOn: false });
      }
      if (url === '/api/terms/kill' && method === 'POST') {
        throw new Error('Close on ended session must not call /api/terms/kill');
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets, adapters } = page;
    // Case 1: session vanishes externally before WS closes -> Session ended. + Close button.
    doc.querySelector('#srail-list .sitem[data-session-id="s-vanish"]').click();
    await settle();
    await settle();
    sessions = [sessions[1]];
    sockets[0].close(1006, 'gone');
    await settle();
    await settle();

    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.match(doc.getElementById('banner-disc-text').textContent, /Session ended\./);
    assert.doesNotMatch(doc.getElementById('banner-disc').textContent, /still running/);
    assert.equal(doc.getElementById('btn-reconnect').hidden, true);
    assert.equal(doc.getElementById('btn-banner-end').hidden, true);
    assert.equal(doc.getElementById('btn-banner-close').hidden, false);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Ended');

    doc.getElementById('btn-banner-close').click();
    await settle();
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-vanish"]'), null);

    // Case 2: session exits with code 0 as WS closes -> Session exited (exit 0). + captured output.
    doc.querySelector('#srail-list .sitem[data-session-id="s-exit"]').click();
    await settle();
    await settle();
    sessions = [{ id: 's-exit', kind: 'shell-local', repo: 'api', label: 'exiting', dead: true, exitStatus: 0 }];
    sockets[1].close(1006, 'closed');
    await settle();
    await settle();

    assert.match(doc.getElementById('banner-disc-text').textContent, /Session exited \(exit 0\)\./);
    assert.equal(doc.getElementById('btn-banner-end').hidden, false);
    assert.equal(doc.getElementById('btn-reconnect').hidden, true);
    assert.deepEqual(adapters[1].writes, ['finished cleanly']);
  } finally {
    page.close();
  }
});

// Bug it catches (#3744): a live attached WebSocket receiving {"type":"exited","exitStatus":1} ignored the
// text control frame and kept showing green Connected instead of flipping the tab dot, updating the status bar
// to Exited (1), and showing the Session exited banner with End session.
test('live WS exited control frame flips tab dot, status bar to Exited (<status>), and shows exit banner', async () => {
  let termsCalls = 0;
  let historyCalls = 0;
  const sessions = [
    { id: 's-live', kind: 'shell-local', repo: 'api', label: 'live job', dead: false, exitStatus: null },
  ];
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        termsCalls += 1;
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-live' });
      }
      if (url.includes('/history') && method === 'GET') {
        historyCalls += 1;
        // Real capture-pane output includes live lines already written over the WebSocket.
        return jsonResp({ lines: ['boom', 'Pane is dead (status 1)'], historySize: 1, alternateOn: false });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-live"]').click();
    await settle();
    await settle();
    sockets[0].open();
    await settle();

    const tabDot = () => doc.querySelector('#tab-list .gtab[data-session-id="s-live"] .dot');
    assert.ok(tabDot().classList.contains('dot-ok'));
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
    assert.equal(doc.getElementById('banner-disc').hidden, true);

    // Malformed exited frames and pong frames must not flip a live session to exited.
    sockets[0].receive(JSON.stringify({ type: 'pong' }));
    sockets[0].receive(JSON.stringify({ type: 'exited', exitStatus: '1' }));
    sockets[0].receive(JSON.stringify({ type: 'exited', exitStatus: 1, extra: true }));
    sockets[0].receive('not json');
    await settle();
    assert.ok(tabDot().classList.contains('dot-ok'));
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');

    const termsBefore = termsCalls;
    sockets[0].receive(new TextEncoder().encode('boom\r\n').buffer);
    sockets[0].receive(JSON.stringify({ type: 'exited', exitStatus: 1 }));
    await settle();

    assert.equal(tabDot().classList.contains('dot-ok'), false);
    assert.ok(tabDot().classList.contains('dot-muted'));
    const railItem = doc.querySelector('#srail-list .sitem[data-session-id="s-live"]');
    assert.ok(railItem.classList.contains('sitem-dead'));
    assert.equal(railItem.querySelector('.chip').textContent, 'exited');
    assert.equal(doc.getElementById('sbar-state').textContent, 'Exited (1)');
    assert.ok(doc.getElementById('sbar-state').classList.contains('chip-bad'));
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.match(doc.getElementById('banner-disc-text').textContent, /Session exited \(exit 1\)\./);
    assert.equal(doc.getElementById('btn-banner-end').hidden, false);
    assert.equal(doc.getElementById('btn-reconnect').hidden, true);
    assert.deepEqual(adapters[0].writes, ['boom\r\n', '\x1bcboom\r\nPane is dead (status 1)']);
    assert.equal(historyCalls, 1);

    // Subsequent close frame from the server must not re-fetch /api/terms or flicker back to Disconnected.
    sockets[0].close(1000, 'session exited');
    await settle();
    assert.equal(termsCalls, termsBefore);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Exited (1)');
  } finally {
    page.close();
  }
});

// Bug it catches (#3757): + and + New terminal stayed enabled when logged out, opening an Unlock modal that cannot succeed.
test('+ and + New terminal are disabled when unauthenticated', async () => {
  const page = await bootPage('https://localhost:8443/terminal', () => jsonResp('log in', 401));
  try {
    const { doc } = page;
    assert.equal(doc.getElementById('btn-new').disabled, true);
    assert.equal(doc.getElementById('btn-rail-new').disabled, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#3757): + and + New terminal stayed enabled when mode is off, opening an Unlock modal that cannot succeed.
test('+ and + New terminal are disabled when mode is off', async () => {
  const page = await bootPage('https://localhost:8443/terminal', (url) => (
    url === '/me'
      ? jsonResp({ user: 'ana', role: 'member', mfa: false })
      : jsonResp({ mode: 'off', enrolled: false, unlocked: false })
  ));
  try {
    const { doc } = page;
    assert.equal(doc.getElementById('btn-new').disabled, true);
    assert.equal(doc.getElementById('btn-rail-new').disabled, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#3757): + and + New terminal stayed enabled when unenrolled, opening an Unlock modal that cannot succeed.
test('+ and + New terminal are disabled when unenrolled', async () => {
  const page = await bootPage('https://localhost:8443/terminal', (url) => (
    url === '/me'
      ? jsonResp({ user: 'ana', role: 'member', mfa: false })
      : jsonResp({ mode: 'local', enrolled: false, unlocked: false })
  ));
  try {
    const { doc } = page;
    assert.equal(doc.getElementById('btn-new').disabled, true);
    assert.equal(doc.getElementById('btn-rail-new').disabled, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#3757): ticket and WebSocket error states showed no #banner-disc message or Retry action,
// and Retry could not reconnect after a WebSocket error while entry.ws was still non-null.
test('error state from ticket failure and WS error shows persisted message and Retry banner', async () => {
  let ticketCalls = 0;
  const sessions = [{ id: 's-err', kind: 'shell-local', repo: 'api', label: 'err shell' }];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      ticketCalls += 1;
      if (ticketCalls === 1) return jsonResp('ticket boom', 500);
      return jsonResp({ ticket: `tok-${ticketCalls}` });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-err"]').click();
    await settle();
    await settle();

    assert.equal(doc.getElementById('sbar-state').textContent, 'Error');
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.ok(doc.getElementById('banner-disc').classList.contains('bad'));
    assert.match(doc.getElementById('banner-disc-text').textContent, /ticket boom/);
    assert.equal(doc.getElementById('btn-reconnect').hidden, false);
    assert.equal(doc.getElementById('btn-reconnect').textContent, 'Retry');
    assert.equal(doc.getElementById('term-notice').hidden, true);

    // Retry fetches a new ticket and opens the WebSocket.
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    sockets[0].dispatchEvent(new Event('error'));
    await settle();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Error');
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.match(doc.getElementById('banner-disc-text').textContent, /WebSocket connection failed/i);

    // Retry after WS error (with entry.ws still non-null) closes the failed socket and opens a new one.
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    assert.equal(sockets.length, 2);
    sockets[1].open();
    assert.equal(doc.getElementById('banner-disc').hidden, true);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
  } finally {
    page.close();
  }
});

// Bug it catches (#3757): embedded #btn-popout dropped state.activeId and F6/Ctrl+Shift+Escape could not escape
// focus back to the Board parent or fall back to #btn-new.
test('embedded pop-out preserves active session and focus escape notifies parent or falls back to #btn-new', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const posted = [];
  const embedded = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?open=foreman&repo=api',
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-emb' });
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      Object.defineProperty(w, 'self', { configurable: true, value: {} });
      Object.defineProperty(w, 'parent', {
        configurable: true,
        value: { postMessage: (msg, origin) => posted.push({ msg, origin }) },
      });
    },
  });
  try {
    const { w, doc, focusLog } = embedded;
    const popout = doc.getElementById('btn-popout');
    assert.equal(popout.getAttribute('href'), '/terminal?open=foreman&repo=api');
    doc.getElementById('new-cancel').click();
    doc.querySelector('#srail-list .sitem[data-session-id="s-2"]').click();
    await settle();
    await settle();
    assert.equal(popout.getAttribute('href'), '/terminal?open=foreman&repo=api&session=s-2');

    // Focus escape from topbar (Ctrl+Shift+Escape) notifies parent with origin check.
    posted.length = 0;
    doc.getElementById('btn-rail').focus();
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true }));
    assert.deepEqual(JSON.parse(JSON.stringify(posted)), [{ msg: { type: 'conveyor-term-focus-escape' }, origin: 'https://localhost:8443' }]);

    // When preferred #btn-rail is hidden (rail not collapsed), F6 from panes falls back to #btn-new.
    const btnRail = doc.getElementById('btn-rail');
    btnRail.hidden = true;
    doc.getElementById('pane-host').tabIndex = -1;
    doc.getElementById('pane-host').focus();
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'F6', bubbles: true, cancelable: true }));
    assert.equal(focusLog.at(-1), doc.getElementById('btn-new'));
  } finally {
    embedded.close();
  }
});

const LAST_SESSION_KEY = 'conveyor-terminal-last-session-1';
function makeLastSessionFetch(getSessions, targets = [], onKill = null) {
  return (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: getSessions(), targets });
    }
    if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-last' });
    if (url === '/api/terms/kill' && method === 'POST' && onKill) return onKill(opts);
    throw new Error(`unexpected fetch: ${method} ${url}`);
  };
}

// Bug it catches (#3859): reloading /terminal with no query forgot the last opened session and showed "No terminal open",
// or switching tabs failed to update the stored id.
test('last opened session reopens on reload without query and updates on tab switch', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const restored = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    fetchHandler: makeLastSessionFetch(() => sessions),
    setup: (w) => { w.localStorage.setItem(LAST_SESSION_KEY, 's-2'); },
  });
  try {
    const { doc, calls, sockets, w } = restored;
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-2"]').classList.contains('active'));
    assert.equal(doc.getElementById('term-empty').hidden, true);
    assert.equal(calls.filter((c) => c.url === '/api/terms/ticket' && c.opts.method === 'POST').length, 1);
    assert.equal(sockets.length, 1);

    doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').click();
    await settle();
    await settle();
    assert.equal(w.localStorage.getItem(LAST_SESSION_KEY), 's-1');
  } finally {
    restored.close();
  }
});

// Bug it catches (#3859): a stored session id no longer listed by /api/terms tried to attach instead of showing "No terminal open".
test('stored session missing from /api/terms shows No terminal open', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const stale = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    fetchHandler: makeLastSessionFetch(() => sessions),
    setup: (w) => { w.localStorage.setItem(LAST_SESSION_KEY, 's-gone'); },
  });
  try {
    const { doc, calls, sockets } = stale;
    assert.equal(doc.getElementById('term-empty').hidden, false);
    assert.equal(doc.getElementById('empty-title').textContent, 'No terminal open');
    assert.equal(calls.filter((c) => c.url === '/api/terms/ticket').length, 0);
    assert.equal(sockets.length, 0);
  } finally {
    stale.close();
  }
});

// Bug it catches (#3859): ?open= links reopened the stored last session instead of running the New terminal modal flow.
test('?open= query skips stored session and opens New terminal modal', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api' }];
  const withOpen = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?open=foreman:api',
    fetchHandler: makeLastSessionFetch(() => sessions, targets),
    setup: (w) => { w.localStorage.setItem(LAST_SESSION_KEY, 's-2'); },
  });
  try {
    const { doc, calls, sockets } = withOpen;
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-project').value, 'api');
    assert.equal(calls.filter((c) => c.url === '/api/terms/ticket').length, 0);
    assert.equal(sockets.length, 0);
  } finally {
    withOpen.close();
  }
});

// Bug it catches (#3859, E1): ending the active session switched the UI to the surviving tab without updating localStorage.
test('closing the active session saves the replacement session to localStorage', async () => {
  let sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    fetchHandler: makeLastSessionFetch(() => sessions, [], () => {
      sessions = [sessions[0]];
      return jsonResp({ ok: true });
    }),
  });
  try {
    const { doc, w } = page;
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').click();
    await settle();
    await settle();
    doc.querySelector('#tab-list .gtab[data-session-id="s-2"]').click();
    await settle();
    await settle();
    assert.equal(w.localStorage.getItem(LAST_SESSION_KEY), 's-2');

    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    await settle();
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').classList.contains('active'));
    assert.equal(w.localStorage.getItem(LAST_SESSION_KEY), 's-1');
  } finally {
    page.close();
  }
});

// Bug it catches (#3859, E1): applyCapability dropping the active dead tab left localStorage pointing at the deleted session.
test('applyCapability dropping the active dead tab saves the replacement session to localStorage', async () => {
  let sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    fetchHandler: makeLastSessionFetch(() => sessions),
  });
  try {
    const { doc, w } = page;
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').click();
    await settle();
    await settle();
    doc.querySelector('#tab-list .gtab[data-session-id="s-2"]').click();
    await settle();
    await settle();
    assert.equal(w.localStorage.getItem(LAST_SESSION_KEY), 's-2');

    sessions = [sessions[0]];
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    await settle();
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').classList.contains('active'));
    assert.equal(w.localStorage.getItem(LAST_SESSION_KEY), 's-1');
  } finally {
    page.close();
  }
});

// Bug it catches (#3757): /terminal?session=<id> ignored the popped-out session and opened the New modal instead.
test('?session= activates the named session without opening the New modal', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const popped = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?open=foreman&repo=api&session=s-2',
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-pop' });
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets } = popped;
    assert.equal(doc.getElementById('modal-new').hidden, true);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-2"]').classList.contains('active'));
    assert.equal(sockets.length, 1);
  } finally {
    popped.close();
  }
});

// Bug it catches (#3757 E1): Copy attach command notice stayed visible after switching tabs and hid a later
// /api/terms load error because syncNotice ranked noticeText before loadError.
test('transient copy notice clears on tab switch and does not hide a later /api/terms load error', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell', attachCommand: "tmux -S '/tmp/s' attach-session -t '=s-1'" },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell', attachCommand: "tmux -S '/tmp/s' attach-session -t '=s-2'" },
  ];
  let failTerms = false;
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        if (failTerms) return jsonResp('terms unavailable', 500);
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (target === '/me' && method === 'GET') return jsonResp({ user: 'admin', role: 'admin', mfa: true });
      if (target === '/api/terms/policy' && method === 'POST') return jsonResp({ mode: 'local', enrolled: true, revoked: false });
      if (target === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}`, sessionId: body.sessionId, expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
    setup: (w) => {
      Object.defineProperty(w.navigator, 'clipboard', {
        configurable: true,
        value: { writeText: async () => {} },
      });
    },
  });
  try {
    const { doc, sockets } = page;
    const notice = doc.getElementById('term-notice');
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();

    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.equal(notice.hidden, false);
    assert.match(notice.textContent, /Copied attach command/);

    doc.querySelector('#tab-list .gtab[data-session-id="s-2"]').click();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(notice.textContent, '');

    sockets[1].open();
    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.match(notice.textContent, /Copied attach command/);

    failTerms = true;
    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    doc.getElementById('policy-submit').click();
    await settle();
    await settle();
    await settle();
    assert.equal(notice.hidden, false);
    assert.match(notice.textContent, /terms unavailable/);
  } finally {
    page.close();
  }
});

// Bug it catches (#3757 follow-up F1): sticky clipboard errors stayed ahead of hostError/foremenError forever
// because clearNotice skipped sticky notices and WS events, reconnect, and successful loadTerms never restored them.
test('clipboard error shows over hostError, then tab switch, WS close, reconnect, and loadTerms restore hostError', async () => {
  const hostErr = 'build host unreachable';
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell', attachCommand: "tmux attach -t '=s-1'" },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell', attachCommand: "tmux attach -t '=s-2'" },
  ];
  let failTicket = false;
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [], hostError: hostErr });
      }
      if (target === '/me' && method === 'GET') return jsonResp({ user: 'admin', role: 'admin', mfa: true });
      if (target === '/api/terms/policy' && method === 'POST') return jsonResp({ mode: 'local', enrolled: true, revoked: false });
      if (target === '/api/terms/ticket' && method === 'POST') {
        if (failTicket) return jsonResp('ticket unavailable', 500);
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}`, sessionId: body.sessionId, expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
    setup: (w) => {
      Object.defineProperty(w.navigator, 'clipboard', {
        configurable: true,
        value: {
          readText: async () => { throw new Error('denied'); },
          writeText: async () => { throw new Error('denied'); },
        },
      });
    },
  });
  try {
    const { doc, sockets } = page;
    const notice = doc.getElementById('term-notice');
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, hostErr);

    doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(notice.textContent, hostErr);

    // Tab switch restores hostError after a clipboard write error.
    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.match(notice.textContent, /Clipboard write is unavailable/);
    doc.querySelector('#tab-list .gtab[data-session-id="s-2"]').click();
    await settle();
    await settle();
    sockets[1].open();
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, hostErr);

    // WebSocket close restores hostError after a clipboard write error.
    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.match(notice.textContent, /Clipboard write is unavailable/);
    sockets[1].close(1006, 'lost');
    await settle();
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, hostErr);

    // Reconnect attempt restores hostError even if ticket creation fails.
    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.match(notice.textContent, /Clipboard write is unavailable/);
    failTicket = true;
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, hostErr);
    failTicket = false;
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    sockets[2].open();
    assert.equal(notice.textContent, hostErr);

    // Successful loadTerms() (via Policy save) restores hostError after a clipboard write error.
    doc.getElementById('btn-sbar-attach').click();
    await settle();
    assert.match(notice.textContent, /Clipboard write is unavailable/);
    doc.getElementById('btn-policy').click();
    await settle();
    await settle();
    doc.getElementById('policy-submit').click();
    await settle();
    await settle();
    await settle();
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, hostErr);
  } finally {
    page.close();
  }
});

// Bug it catches (#3765 slice 1): focusing or showing /terminal did not refresh /api/terms, and deleted sessions stayed open as stale tabs.
test('window focus and visibilitychange refresh loadTerms and applyCapability disposes tabs missing from data.sessions', async () => {
  let sessions = [
    { id: 's-keep', kind: 'shell-local', repo: 'api', label: 'keep shell' },
    { id: 's-gone', kind: 'shell-local', repo: 'web', label: 'gone shell' },
  ];
  let termsCalls = 0;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        termsCalls += 1;
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: `tok-${JSON.parse(opts.body).sessionId}` });
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-gone"]').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(doc.querySelectorAll('#tab-list .gtab').length, 2);
    assert.equal(doc.querySelectorAll('#pane-host .pane').length, 1);

    // Hidden visibilitychange must not refresh.
    const beforeHidden = termsCalls;
    Object.defineProperty(doc, 'hidden', { configurable: true, get: () => true });
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    assert.equal(termsCalls, beforeHidden);

    // Session removed externally -> window focus refreshes and disposes the dead/deleted tab and pane.
    let now = 5000;
    w.performance.now = () => now;
    sessions = [sessions[0]];
    w.dispatchEvent(new w.Event('focus'));
    Object.defineProperty(doc, 'hidden', { configurable: true, get: () => false });
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    await settle();
    assert.equal(termsCalls, beforeHidden + 1, 'focus and visibility must share the in-flight load');
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    assert.equal(termsCalls, beforeHidden + 1, 'a fast response must not cause a second load on return');
    assert.equal(sockets[0].readyState, 3);
    assert.equal(adapters[0].disposed, true);
    assert.equal(doc.querySelectorAll('#pane-host .pane').length, 0);
    assert.deepEqual([...doc.querySelectorAll('#tab-list .gtab')].map((b) => b.dataset.sessionId), ['s-keep']);

    // The browser tab returns while Overview still hides the frame. Refresh must keep desktop controls.
    w.innerWidth = 0;
    w.innerHeight = 0;
    sessions.push({ id: 's-new', kind: 'shell-local', repo: 'api', label: 'new shell' });
    now += 1000;
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    assert.equal(termsCalls, beforeHidden + 2);
    assert.equal(doc.querySelectorAll('#tab-list .gtab').length, 2);
    assert.equal(doc.querySelector('.srail-head span:last-child').textContent, 'local');
    assert.equal(doc.querySelector('[data-session-id="s-new"] .sitem-close').textContent, '×');
  } finally {
    page.close();
  }
});

// Bug it catches (#3765 slice 1): rapid A->B tab switch left A's in-flight ticket fetch opening a hidden WebSocket after B was active.
test('rapid A-to-B tab switch cancels stale A connect before opening a WebSocket', async () => {
  const sessions = [
    { id: 's-a', kind: 'shell-local', repo: 'api', label: 'A' },
    { id: 's-b', kind: 'shell-local', repo: 'web', label: 'B' },
  ];
  let resolveTicketA = null;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        if (sessionId === 's-a') return new Promise((resolve) => { resolveTicketA = () => resolve(jsonResp({ ticket: 'tok-a' })); });
        return jsonResp({ ticket: 'tok-b' });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-a"]').click();
    await settle();
    // Switch to B while A's ticket request is still in flight.
    doc.querySelector('#srail-list .sitem[data-session-id="s-b"]').click();
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    assert.match(sockets[0].url, /\/s-b\?cols=120&rows=36$/);

    // Resolving stale A's ticket must not open a hidden WebSocket for A.
    resolveTicketA();
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    assert.match(sockets[0].url, /\/s-b\?cols=120&rows=36$/);
  } finally {
    page.close();
  }
});

// Bug it catches (#3765 slice 1): replacing an active pane in split mode leaked the replaced pane WebSocket.
test('split-mode switch closes the replaced pane WebSocket', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'one' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'two' },
    { id: 's-3', kind: 'shell-local', repo: 'ops', label: 'three' },
  ];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: `tok-${JSON.parse(opts.body).sessionId}` });
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();
    doc.getElementById('btn-split').click();
    await settle();
    await settle();
    assert.equal(sockets.length, 2);
    sockets[1].open();

    // Replace active split pane s-1 with s-3 -> s-1's socket closes while s-2 stays open.
    doc.querySelector('#tab-list .gtab[data-session-id="s-3"]').click();
    await settle();
    await settle();
    assert.equal(sockets[0].readyState, 3);
    assert.equal(sockets[1].readyState, 1);
    assert.equal(sockets.length, 3);
    assert.match(sockets[2].url, /\/s-3\?cols=120&rows=36$/);

    // Switching back to s-1 must reconnect automatically instead of sticking on Disconnected.
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').click();
    await settle();
    await settle();
    assert.equal(sockets[2].readyState, 3);
    assert.equal(sockets.length, 4);
    assert.match(sockets[3].url, /\/s-1\?cols=120&rows=36$/);
    assert.equal(doc.getElementById('banner-disc').hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches: the sixth drop required a click or lost the old terminal output.
test('auto-reconnect keeps text past five retries and Disconnect cancels backoff and closes History', async () => {
  const sessions = [{ id: 's-r', kind: 'shell-local', repo: 'api', label: 'retry shell' }];
  const timers = [];
  let nextTimerId = 1;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-r' });
      if (url === '/api/terms/s-r/history?lines=2000' && method === 'GET') {
        return jsonResp({ lines: ['hi'], historySize: 1, alternateOn: false });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      w.setTimeout = (fn, ms) => {
        const rec = { id: nextTimerId++, fn, ms, cleared: false };
        timers.push(rec);
        return rec.id;
      };
      w.clearTimeout = (id) => {
        const rec = timers.find((t) => t.id === id);
        if (rec) rec.cleared = true;
      };
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-r"]').click();
    await settle();
    await settle();
    // Disconnect button stays hidden while WebSocket is still CONNECTING (readyState === 0).
    assert.equal(sockets[0].readyState, 0);
    assert.equal(doc.getElementById('btn-sbar-disconnect').hidden, true);
    sockets[0].open();
    assert.equal(doc.getElementById('btn-sbar-disconnect').hidden, false);

    sockets[0].receive(new TextEncoder().encode('before').buffer);
    const expectedDelays = [1000, 2000, 4000, 8000, 8000, 8000];
    for (let i = 0; i < expectedDelays.length; i += 1) {
      const before = timers.length;
      sockets[i].close(1006, 'drop');
      await settle();
      await settle();
      assert.equal(doc.getElementById('banner-disc').hidden, true, `banner hidden during attempt ${i + 1}`);
      assert.equal(doc.getElementById('sbar-state').textContent, 'Reconnecting…');
      assert.equal(timers.length, before + 1);
      const timer = timers.at(-1);
      assert.equal(timer.ms, expectedDelays[i]);
      assert.equal(timer.cleared, false);
      timer.fn();
      await settle();
      await settle();
      assert.equal(sockets.length, i + 2);
    }

    sockets[6].open();
    sockets[6].receive(new TextEncoder().encode('after').buffer);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
    assert.deepEqual(page.adapters[0].writes, ['before', 'after']);

    // Open History then click Disconnect -> History overlay closes and Disconnected banner shows.
    doc.getElementById('btn-history').click();
    await settle();
    assert.equal(doc.getElementById('history-ov').hidden, false);
    doc.getElementById('btn-sbar-disconnect').click();
    await settle();
    assert.equal(doc.getElementById('history-ov').hidden, true);
    assert.equal(doc.getElementById('banner-disc').hidden, false);

    // Trigger a pending reconnect timer, then Disconnect via End modal -> pending timer is cleared.
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    sockets[7].open();
    const beforeDropCount = timers.length;
    sockets[7].close(1006, 'drop');
    await settle();
    await settle();
    assert.equal(timers.length, beforeDropCount + 1);
    const pendingTimer = timers.at(-1);
    assert.equal(pendingTimer.cleared, false);
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-disconnect').click();
    await settle();
    assert.equal(pendingTimer.cleared, true);
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.equal(doc.getElementById('btn-reconnect').hidden, false);
    assert.doesNotMatch(doc.getElementById('banner-disc-text').textContent, /still running/i);
  } finally {
    page.close();
  }
});

// Bug it catches (#3765 slice 1): handleEndConfirm did not treat 404 as ended, and stale kill completions
// overwrote another session's End modal or closed another session's History overlay.
test('handleEndConfirm treats 404 as ended and kill completions ignore stale modal and tab switches', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'one', dead: true, exitStatus: 1 },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'two', dead: true, exitStatus: 0 },
  ];
  let rejectKill1 = null;
  let resolveKill2 = null;
  let killCalls = 0;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url.includes('/history') && method === 'GET') {
        return jsonResp({ lines: ['exit line'], historySize: 1, alternateOn: false });
      }
      if (url === '/api/terms/kill' && method === 'POST') {
        killCalls += 1;
        const { sessionId } = JSON.parse(opts.body);
        if (sessionId === 's-1' && killCalls === 1) return jsonResp('not found', 404);
        if (sessionId === 's-1') return new Promise((_, reject) => { rejectKill1 = () => reject(Object.assign(new Error('late error'), { status: 500 })); });
        return new Promise((resolve) => { resolveKill2 = () => resolve(jsonResp({ killed: true })); });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();

    // 404 in End modal marks the session ended and closes the modal cleanly.
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    assert.equal(doc.getElementById('modal-end').hidden, true);
    assert.match(doc.getElementById('banner-disc-text').textContent, /Session ended\./);

    // Re-open End modal for s-1, fire kill, close modal, open End modal for s-2 -> late s-1 error must not hit s-2.
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    doc.getElementById('end-cancel').click();
    doc.querySelector('#srail-list .sitem[data-session-id="s-2"]').click();
    await settle();
    await settle();
    doc.getElementById('btn-sbar-end').click();
    rejectKill1();
    await settle();
    assert.equal(doc.getElementById('modal-end').hidden, false);
    assert.equal(doc.getElementById('end-error').hidden, true);
    assert.equal(doc.getElementById('end-error').textContent, '');
    doc.getElementById('end-cancel').click();

    // Re-opening End modal for the same session while its kill is in flight must receive the error and re-enable End.
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').click();
    await settle();
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    doc.getElementById('end-cancel').click();
    doc.getElementById('btn-sbar-end').click();
    assert.equal(doc.getElementById('end-confirm').disabled, true);
    rejectKill1();
    await settle();
    assert.equal(doc.getElementById('modal-end').hidden, false);
    assert.equal(doc.getElementById('end-error').hidden, false);
    assert.match(doc.getElementById('end-error').textContent, /late error/);
    assert.equal(doc.getElementById('end-confirm').disabled, false);
    doc.getElementById('end-cancel').click();

    // Banner End on s-2, switch to s-1 and open s-1 History -> resolving s-2 kill must not close s-1 History.
    doc.querySelector('#tab-list .gtab[data-session-id="s-2"]').click();
    await settle();
    doc.getElementById('btn-banner-end').click();
    await settle();
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').click();
    await settle();
    doc.getElementById('btn-history').click();
    await settle();
    assert.equal(doc.getElementById('history-ov').hidden, false);
    resolveKill2();
    await settle();
    assert.equal(doc.getElementById('history-ov').hidden, false);
  } finally {
    page.close();
  }
});

// Bug it catches (#3765 slice 1): reopening End modal for the same session while its kill is in flight re-enabled
// end-confirm or left the modal open after removeSession deleted the tab.
test('reopened End modal closes when its in-flight kill succeeds', async () => {
  const sessions = [{ id: 's-1', kind: 'shell-local', repo: 'api', label: 'one', dead: true, exitStatus: 1 }];
  let resolveKill = null;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url.includes('/history') && method === 'GET') {
        return jsonResp({ lines: ['exit line'], historySize: 1, alternateOn: false });
      }
      if (url === '/api/terms/kill' && method === 'POST') {
        return new Promise((resolve) => { resolveKill = () => resolve(jsonResp({ killed: true })); });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    doc.getElementById('end-cancel').click();
    doc.getElementById('btn-sbar-end').click();
    assert.equal(doc.getElementById('end-confirm').disabled, true);
    resolveKill();
    await settle();
    assert.equal(doc.getElementById('modal-end').hidden, true);
    assert.equal(doc.getElementById('end-confirm').disabled, false);
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]'), null);
  } finally {
    page.close();
  }
});

// Bug it catches (#3765 slice 1): entry.exitStatus was dropped when a later /api/terms refresh lacked exitStatus,
// and rejected document.fonts.ready threw an unhandled rejection.
test('chrome guards preserve entry.exitStatus on refresh and catch fonts.ready rejection', async () => {
  let sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'one' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'two' },
  ];
  let rejectFonts = null;
  let unhandled = null;
  const onUnhandled = (err) => { unhandled = err; };
  process.on('unhandledRejection', onUnhandled);
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: `tok-${JSON.parse(opts.body).sessionId}` });
      if (url === '/api/terms/s-2/history?lines=2000' && method === 'GET') {
        return jsonResp({ lines: ['Pane is dead (status 7)'], historySize: 1, alternateOn: false });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      const ready = new Promise((_, reject) => { rejectFonts = reject; });
      Object.defineProperty(w.document, 'fonts', { configurable: true, value: { ready } });
    },
  });
  try {
    const { w, doc, sockets } = page;
    // Rejected document.fonts.ready is caught instead of triggering unhandledRejection.
    rejectFonts(new Error('font failed'));
    await settle();
    assert.equal(unhandled, null);

    // Deliver exited frame on s-2 with exitStatus 7, then refresh with exitStatus: null -> entry.exitStatus is preserved.
    doc.querySelector('#srail-list .sitem[data-session-id="s-2"]').click();
    await settle();
    await settle();
    sockets[0].open();
    sockets[0].receive(JSON.stringify({ type: 'exited', exitStatus: 7 }));
    await settle();
    sessions = [
      sessions[0],
      { id: 's-2', kind: 'shell-local', repo: 'web', label: 'two', dead: true, exitStatus: null },
    ];
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Exited (7)');
    assert.ok(doc.getElementById('sbar-state').classList.contains('chip-bad'));
    assert.ok(doc.querySelector('#srail-list .sitem[data-session-id="s-2"] .chip').classList.contains('chip-bad'));
    assert.match(doc.getElementById('banner-disc-text').textContent, /Session exited \(exit 7\)\./);
  } finally {
    process.off('unhandledRejection', onUnhandled);
    page.close();
  }
});

// Bug it catches (#3769): tabs lacked individual × close buttons or routed close through activeId, switching or killing
// the wrong session instead of only the clicked tab.
test('tab close buttons target only the clicked session without disturbing the active tab', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'one' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'two' },
    { id: 's-3', kind: 'shell-local', repo: 'ops' },
  ];
  const ticketCalls = [];
  const killCalls = [];
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        ticketCalls.push(sessionId);
        return jsonResp({ ticket: `tok-${sessionId}`, sessionId });
      }
      if (url === '/api/terms/kill' && method === 'POST') {
        const body = JSON.parse(opts.body);
        killCalls.push(body);
        return jsonResp({ killed: true, sessionId: body.sessionId });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets, adapters } = page;
    // Open s-1 and s-2, then keep s-1 active.
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    doc.querySelector('#tab-list .gtab[data-session-id="s-2"] .gtab-sel').click();
    await settle();
    await settle();
    sockets[1].open();
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"] .gtab-sel').click();
    await settle();

    // Every tab and rail row has its own non-nested × close button with aria-label="Close <label>" (id fallback).
    for (const [id, name] of [['s-1', 'one'], ['s-2', 'two'], ['s-3', 's-3']]) {
      const tabClose = doc.querySelector(`#tab-list .gtab[data-session-id="${id}"] .gtab-close`);
      const railClose = doc.querySelector(`#srail-list .sitem[data-session-id="${id}"] .sitem-close`);
      assert.equal(tabClose.textContent, '×');
      assert.equal(tabClose.getAttribute('aria-label'), `Close ${name}`);
      assert.equal(tabClose.parentElement.closest('button'), null);
      assert.equal(railClose.textContent, '×');
      assert.equal(railClose.getAttribute('aria-label'), `Close ${name}`);
      assert.equal(railClose.parentElement.closest('button'), null);
    }

    // Inactive tab × opens End modal for s-2 without switching activeId or opening a new ticket.
    const ticketsBefore = ticketCalls.length;
    doc.querySelector('#tab-list .gtab[data-session-id="s-2"] .gtab-close').click();
    assert.equal(doc.getElementById('modal-end').hidden, false);
    assert.equal(doc.getElementById('end-title').textContent, 'End two?');
    assert.equal(doc.getElementById('end-disconnect').disabled, false);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').classList.contains('active'));
    assert.equal(ticketCalls.length, ticketsBefore);

    // Disconnect in the modal disconnects only s-2; s-1 stays active and connected.
    doc.getElementById('end-disconnect').click();
    assert.deepEqual(killCalls, []);
    assert.equal(sockets[1].readyState, 3);
    assert.equal(adapters[1].disposed, false);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-2"] .dot').classList.contains('dot-muted'));
    assert.equal(sockets[0].readyState, 1);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');

    // Confirming End on inactive s-2 tab removes only s-2; s-1 stays connected and s-3 stays open.
    doc.querySelector('#tab-list .gtab[data-session-id="s-2"] .gtab-close').click();
    doc.getElementById('end-confirm').click();
    await settle();
    assert.deepEqual(killCalls, [{ sessionId: 's-2' }]);
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-2"]'), null);
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-2"]'), null);
    assert.equal(adapters[1].disposed, true);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').classList.contains('active'));
    assert.equal(sockets[0].readyState, 1);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-3"]'));

    // Active tab × closes only s-1 and leaves s-3 untouched.
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"] .gtab-close').click();
    assert.equal(doc.getElementById('end-title').textContent, 'End one?');
    doc.getElementById('end-confirm').click();
    await settle();
    assert.deepEqual(killCalls, [{ sessionId: 's-2' }, { sessionId: 's-1' }]);
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]'), null);
    assert.equal(adapters[0].disposed, true);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-3"]'));
    assert.ok(doc.querySelector('#srail-list .sitem[data-session-id="s-3"]'));
  } finally {
    page.close();
  }
});

// Bug it catches (#3769): rail row × buttons switched activeId, left Disconnect enabled for an unopened session, or
// closed the wrong session instead of only the targeted rail row.
test('rail row close buttons target only the clicked session and disable Disconnect for unopened sessions', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'one' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'two' },
    { id: 's-3', kind: 'shell-local', repo: 'ops', label: 'three' },
  ];
  const ticketCalls = [];
  const killCalls = [];
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        ticketCalls.push(sessionId);
        return jsonResp({ ticket: `tok-${sessionId}`, sessionId });
      }
      if (url === '/api/terms/kill' && method === 'POST') {
        const body = JSON.parse(opts.body);
        killCalls.push(body);
        return jsonResp({ killed: true, sessionId: body.sessionId });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();

    // Inactive unopened rail row × disables Disconnect, keeps s-1 active, and sends no ticket request.
    doc.querySelector('#srail-list .sitem[data-session-id="s-2"] .sitem-close').click();
    assert.equal(doc.getElementById('modal-end').hidden, false);
    assert.equal(doc.getElementById('end-title').textContent, 'End two?');
    assert.equal(doc.getElementById('end-disconnect').disabled, true);
    assert.ok(doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').classList.contains('active'));
    assert.deepEqual(ticketCalls, ['s-1']);

    // Confirming End closes only s-2; s-1 stays connected and s-3 stays open.
    doc.getElementById('end-confirm').click();
    await settle();
    assert.deepEqual(killCalls, [{ sessionId: 's-2' }]);
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-2"]'), null);
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-2"]'), null);
    assert.equal(sockets[0].readyState, 1);
    assert.ok(doc.querySelector('#srail-list .sitem[data-session-id="s-3"]'));

    // Active rail row × re-enables Disconnect for the open tab and confirming ends only s-1.
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"] .sitem-close').click();
    assert.equal(doc.getElementById('end-title').textContent, 'End one?');
    assert.equal(doc.getElementById('end-disconnect').disabled, false);
    assert.deepEqual(ticketCalls, ['s-1']);
    doc.getElementById('end-confirm').click();
    await settle();
    assert.deepEqual(killCalls, [{ sessionId: 's-2' }, { sessionId: 's-1' }]);
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-1"]'), null);
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]'), null);
    assert.equal(adapters[0].disposed, true);
    assert.ok(doc.querySelector('#srail-list .sitem[data-session-id="s-3"]'));
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-3"]'));
  } finally {
    page.close();
  }
});

// Bug it catches (#3765 slice 2): invalid researchClis[repo] values left submit enabled with cli:'',
// unconfigured research repos focused #new-cancel instead of #new-project, empty cli stayed submittable,
// and .choice.picked showed static "Local shell · Local" copy for every selection.
test('invalid researchClis and empty cli disable submit, unconfigured repo focuses project select, and .choice.picked updates', async () => {
  const targets = [
    { kind: 'shell-local', repo: 'bad', label: 'bad shell' },
    { kind: 'shell-local', repo: 'sh', label: 'sh shell' },
    { kind: 'shell-local', repo: 'host', label: 'host shell' },
    { kind: 'shell-local', repo: 'ok', label: 'ok shell' },
    { kind: 'shell-host', repo: 'ok', label: 'ok buildbox' },
  ];
  const page = await bootPage('https://localhost:8443/terminal?open=lane-research&repo=bad', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets,
        foremen: [{ repo: 'ok', external: true }],
        researchClis: { bad: 'bogus', sh: 'shell-local', host: 'shell-host', ok: 'codex' },
        models: { ok: { codex: ['cx-1'] } },
      });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { w, doc, focusLog } = page;
    const projSel = doc.getElementById('new-project');
    const cliSel = doc.getElementById('new-cli');
    const submitBtn = doc.getElementById('new-submit');
    const noteEl = doc.getElementById('new-cli-note');
    const pickedEl = doc.querySelector('#modal-new .choice.picked');

    // Invalid researchCli ('bogus') disables cli and submit, warns as unconfigured, and focuses #new-project.
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(projSel.value, 'bad');
    assert.equal(cliSel.disabled, true);
    assert.equal(submitBtn.disabled, true);
    assert.equal(focusLog.at(-1), projSel);
    assert.equal(noteEl.hidden, true);
    assert.match(pickedEl.textContent, /Research lane · Not configured/);
    assert.match(pickedEl.textContent, /bad/);

    for (const invalidRepo of ['sh', 'host']) {
      projSel.value = invalidRepo;
      projSel.dispatchEvent(new w.Event('change'));
      assert.equal(cliSel.disabled, true, `expected cli disabled for ${invalidRepo}`);
      assert.equal(submitBtn.disabled, true, `expected submit disabled for ${invalidRepo}`);
      assert.match(pickedEl.textContent, /Research lane · Not configured/);
    }

    // Valid configured repo enables submit and updates .choice.picked to the configured CLI.
    projSel.value = 'ok';
    projSel.dispatchEvent(new w.Event('change'));
    assert.equal(cliSel.disabled, false);
    assert.equal(cliSel.value, 'codex');
    assert.equal(submitBtn.disabled, false);
    assert.match(pickedEl.textContent, /Research lane · Codex/);
    assert.match(pickedEl.textContent, /ok/);

    // Normal New terminal mode updates .choice.picked for Shell (Where), Foreman CLI (with external note), and empty cli.
    doc.getElementById('new-close').click();
    doc.getElementById('btn-new').click();
    const sessionSel = doc.getElementById('new-session');
    const whereSel = doc.getElementById('new-where');
    projSel.value = 'ok';
    projSel.dispatchEvent(new w.Event('change'));
    sessionSel.value = 'shell';
    sessionSel.dispatchEvent(new w.Event('change'));
    whereSel.value = 'shell-local';
    whereSel.dispatchEvent(new w.Event('change'));
    assert.match(pickedEl.textContent, /Shell · This machine/);
    assert.match(pickedEl.textContent, /ok/);
    assert.equal(noteEl.hidden, true);
    whereSel.value = 'shell-host';
    whereSel.dispatchEvent(new w.Event('change'));
    assert.match(pickedEl.textContent, /Shell · Build host \(SSH\)/);
    assert.equal(noteEl.hidden, true);
    sessionSel.value = 'foreman';
    sessionSel.dispatchEvent(new w.Event('change'));
    cliSel.value = 'claude';
    cliSel.dispatchEvent(new w.Event('change'));
    assert.match(pickedEl.textContent, /Foreman · Claude Code/);
    assert.equal(noteEl.hidden, false);
    assert.match(noteEl.textContent, /another terminal/i);
    cliSel.value = '';
    projSel.dispatchEvent(new w.Event('change'));
    assert.equal(submitBtn.disabled, true);
    assert.match(pickedEl.textContent, /CLI required/);
    assert.equal(noteEl.hidden, true);
  } finally {
    page.close();
  }

  // With no local checkouts at all, #modal-new focuses #new-cancel and updates .choice.picked.
  const emptyPage = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets: [], foremen: [] });
    }
    throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
  });
  try {
    const { doc, focusLog } = emptyPage;
    doc.getElementById('btn-new').click();
    assert.equal(doc.getElementById('new-submit').disabled, true);
    assert.equal(focusLog.at(-1), doc.getElementById('new-cancel'));
    assert.match(doc.querySelector('#modal-new .choice.picked').textContent, /No project available/);
  } finally {
    emptyPage.close();
  }
});

// Bug it catches (#3765 slice 2): async openPolicy captured modalOpener after awaiting /me (restoring focus
// to the wrong element if focus moved during the fetch) and left unsaved policyOrigin across reopens.
test('async openPolicy captures modalOpener before await and clears unsaved policyOrigin on close', async () => {
  let resolveMe = null;
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: false });
    }
    if (url === '/me' && method === 'GET') {
      return new Promise((resolve) => { resolveMe = () => resolve(jsonResp({ user: 'max', role: 'admin', mfa: true })); });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc, focusLog } = page;
    const btnPolicy = doc.getElementById('btn-policy');
    const btnOther = doc.getElementById('btn-new');
    const modeSel = doc.getElementById('policy-mode');
    const originEl = doc.getElementById('policy-origin');

    btnPolicy.focus();
    btnPolicy.click();
    // Move focus away while /me is still in flight.
    btnOther.focus();
    assert.equal(doc.activeElement, btnOther);
    resolveMe();
    await settle();
    await settle();
    assert.equal(doc.getElementById('modal-policy').hidden, false);

    // Edit origin without saving, then Cancel -> origin clears and focus returns to #btn-policy.
    modeSel.value = 'admin-mfa';
    modeSel.dispatchEvent(new w.Event('change'));
    originEl.value = 'https://unsaved.example.com';
    doc.getElementById('policy-cancel').click();
    assert.equal(doc.getElementById('modal-policy').hidden, true);
    assert.equal(originEl.value, '');
    assert.equal(focusLog.at(-1), btnPolicy);

    // Reopening defaults origin back to window.location.origin, and Close also clears unsaved origin.
    btnPolicy.focus();
    btnPolicy.click();
    resolveMe();
    await settle();
    await settle();
    modeSel.value = 'admin-mfa';
    modeSel.dispatchEvent(new w.Event('change'));
    assert.equal(originEl.value, 'https://localhost:8443');
    originEl.value = 'https://other-unsaved.example.com';
    doc.getElementById('policy-close').click();
    assert.equal(originEl.value, '');
  } finally {
    page.close();
  }
});

// Bug it catches (#3765 slice 2): tall modals lacked max-height: 90dvh and scrollable .mbody, clipping
// modal header and footer on short/phone/keyboard viewports.
// Stylesheet rule test: jsdom has no layout engine, so check terminal.css rules directly via cssAt().
test('terminal modal CSS constrains height to 90dvh and scrolls .mbody without clipping header or footer', () => {
  const sheet = read('terminal.css');
  const phone = cssAt(390, sheet);
  assert.match(phone, /\.modal\s*\{[^}]*max-height:\s*90dvh;/);
  assert.match(phone, /\.modal\s*\{[^}]*display:\s*flex;/);
  assert.match(phone, /\.modal\s*\{[^}]*flex-direction:\s*column;/);
  assert.match(phone, /\.mhead\s*\{[^}]*flex-shrink:\s*0;/);
  assert.match(phone, /\.mbody\s*\{[^}]*flex:\s*1\s+1\s+auto;/);
  assert.match(phone, /\.mbody\s*\{[^}]*min-height:\s*0;/);
  assert.match(phone, /\.mbody\s*\{[^}]*overflow-y:\s*auto;/);
  assert.match(phone, /\.mfoot\s*\{[^}]*flex-shrink:\s*0;/);
});

// Bug it catches (#3766): already-mounted /terminal iframe ignored conveyor-term-open messages from its Board parent
// or accepted untrusted origin/source/non-allowlisted payloads.
test('embedded /terminal handles allowlisted conveyor-term-open messages and rejects untrusted ones', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const targets = [
    { kind: 'foreman', repo: 'api', label: 'api' },
    { kind: 'foreman', repo: 'web', label: 'web' },
  ];
  const parentWin = { postMessage() {} };
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?open=foreman&repo=api',
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets });
      }
      if (target === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-msg' });
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
    setup: (w) => {
      Object.defineProperty(w, 'self', { configurable: true, value: {} });
      Object.defineProperty(w, 'parent', { configurable: true, value: parentWin });
    },
  });
  try {
    const { w, doc } = page;
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-project').value, 'api');

    // Wrong origin, wrong source, wrong type, and non-allowlisted-only payloads are ignored.
    const send = (data, origin = 'https://localhost:8443', source = parentWin) => {
      w.dispatchEvent(new w.MessageEvent('message', { data, origin, source }));
    };
    send({ type: 'conveyor-term-open', open: 'foreman', repo: 'web' }, 'https://evil.example', parentWin);
    send({ type: 'conveyor-term-open', open: 'foreman', repo: 'web' }, 'https://localhost:8443', {});
    send({ type: 'other-type', open: 'foreman', repo: 'web' });
    send({ type: 'conveyor-term-open', extra: 'only' });
    assert.equal(doc.getElementById('new-project').value, 'api', 'rejected messages leave modal unchanged');

    // Valid open message updates the already-open New modal and drops extra fields.
    send({ type: 'conveyor-term-open', open: 'foreman', repo: 'web', extra: 'drop' });
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-project').value, 'web');
    assert.equal(doc.getElementById('new-cli').value, 'claude');

    // Close modal, then send a valid session message to activate s-2 without reopening the modal.
    doc.getElementById('new-cancel').click();
    send({ type: 'conveyor-term-open', session: 's-2', extra: 'drop' });
    await settle();
    await settle();
    assert.equal(doc.getElementById('modal-new').hidden, true);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-2"]').classList.contains('active'));
  } finally {
    page.close();
  }
});

// Bug it catches (F2, #3765 follow-up): after a 1006 drop, reconcileClosedSession returned early on the locked
// /api/terms payload (no sessions array), leaving the tab stuck on Connecting… with no banner or unlock button.
test('reconcileClosedSession locks cleanly when /api/terms returns locked payload after 1006 drop', async () => {
  const sessions = [{ id: 's-lk', kind: 'shell-local', repo: 'api', label: 'lock shell' }];
  let locked = false;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        if (locked) return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: false });
        return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-lk' });
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-lk"]').click();
    await settle();
    await settle();
    sockets[0].open();
    locked = true;

    sockets[0].close(1006, '');
    await settle();
    await settle();
    assert.equal(doc.getElementById('sbar-lock').textContent, 'Locked');
    assert.equal(doc.getElementById('term-empty').hidden, false);
    assert.equal(doc.getElementById('btn-empty-unlock').hidden, false);
    assert.equal(doc.getElementById('empty-title').textContent, 'Terminals locked');
    assert.equal(doc.getElementById('sbar-state').hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches (F2, #3765 follow-up): malformed /api/terms response without sessions array left tab stuck on Connecting….
test('reconcileClosedSession falls back to Disconnected banner when /api/terms omits sessions array', async () => {
  const sessions = [{ id: 's-mal', kind: 'shell-local', repo: 'api', label: 'mal shell' }];
  let omitSessions = false;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        if (omitSessions) return jsonResp({ mode: 'local', enrolled: true, unlocked: true });
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-mal' });
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-mal"]').click();
    await settle();
    await settle();
    sockets[0].open();
    omitSessions = true;

    sockets[0].close(1006, 'drop');
    await settle();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Disconnected');
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.equal(doc.getElementById('btn-reconnect').hidden, false);
  } finally {
    page.close();
  }
});

// Bug it catches (#3779): real browsers fire WebSocket error right before close(1006), leaving entry.status === 'error'
// so close skipped reconcileClosedSession and scheduleReconnect permanently.
test('WS error followed by close(1006) reconciles /api/terms and schedules backoff reconnect', async () => {
  const sessions = [{ id: 's-e1006', kind: 'shell-local', repo: 'api', label: 'drop shell' }];
  const timers = [];
  let nextTimerId = 1;
  let termsCalls = 0;
  let ticketCalls = 0;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        termsCalls += 1;
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        ticketCalls += 1;
        return jsonResp({ ticket: `tok-e1006-${ticketCalls}` });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      w.setTimeout = (fn, ms) => {
        const rec = { id: nextTimerId++, fn, ms, cleared: false };
        timers.push(rec);
        return rec.id;
      };
      w.clearTimeout = (id) => {
        const rec = timers.find((t) => t.id === id);
        if (rec) rec.cleared = true;
      };
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-e1006"]').click();
    await settle();
    await settle();
    sockets[0].open();
    const termsBefore = termsCalls;
    const timersBefore = timers.length;

    sockets[0].dispatchEvent(new Event('error'));
    sockets[0].close(1006, 'connection failed');
    await settle();
    await settle();

    assert.equal(termsCalls, termsBefore + 1, 'close(1006) after error must reconcile via /api/terms');
    assert.equal(doc.getElementById('sbar-state').textContent, 'Reconnecting…');
    assert.equal(doc.getElementById('banner-disc').hidden, true);
    const activeTimers = timers.slice(timersBefore).filter((t) => !t.cleared);
    assert.equal(activeTimers.length, 1, 'close(1006) after error must schedule a reconnect timer');
    assert.equal(activeTimers[0].ms, 1000);

    activeTimers[0].fn();
    await settle();
    await settle();
    assert.equal(sockets.length, 2);
    sockets[1].open();
    assert.equal(doc.getElementById('banner-disc').hidden, true);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
  } finally {
    page.close();
  }
});

// Bug it catches: an error before a server close left a live terminal stuck on Error.
test('WS error followed by non-1006 close retries a live session', async () => {
  let ticketCalls = 0;
  const sessions = [{ id: 's-e1002', kind: 'shell-local', repo: 'api', label: 'proto shell' }];
  const timers = [];
  let nextTimerId = 1;
  let termsCalls = 0;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        termsCalls += 1;
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        if (++ticketCalls === 2) return jsonResp('restarting', 503);
        return jsonResp({ ticket: 'tok-e1002' });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      w.setTimeout = (fn, ms) => {
        const rec = { id: nextTimerId++, fn, ms, cleared: false };
        timers.push(rec);
        return rec.id;
      };
      w.clearTimeout = (id) => {
        const rec = timers.find((t) => t.id === id);
        if (rec) rec.cleared = true;
      };
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-e1002"]').click();
    await settle();
    await settle();
    sockets[0].open();
    const termsBefore = termsCalls;
    const timersBefore = timers.length;

    sockets[0].dispatchEvent(new Event('error'));
    sockets[0].close(1002, 'protocol error');
    await settle();
    await settle();

    assert.equal(termsCalls, termsBefore + 1);
    assert.equal(timers.slice(timersBefore).filter((t) => !t.cleared).length, 1);
    timers.at(-1).fn();
    await settle();
    assert.equal(timers.at(-1).ms, 2000);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Reconnecting…');
    assert.equal(doc.getElementById('banner-disc').hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches: a ticket answered after split collapse left the promoted pane stuck on Connecting.
test('ending the active session reconnects a pane hidden during its split ticket request', async () => {
  const sessions = [
    { id: 's-a', kind: 'shell-local', repo: 'api', label: 'tab a' },
    { id: 's-b', kind: 'shell-local', repo: 'web', label: 'tab b' },
  ];
  const full = makeLastSessionFetch(() => sessions, [], () => jsonResp({ killed: true }));
  const pending = Promise.withResolvers();
  let requests = 0;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms/ticket' && JSON.parse(opts.body).sessionId === 's-b' && ++requests === 1) {
        return pending.promise;
      }
      return full(url, opts);
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('.sitem[data-session-id="s-a"]').click();
    await settle();
    sockets[0].open();
    doc.getElementById('btn-split').click();
    await settle();
    assert.equal(requests, 1);
    doc.getElementById('btn-split').click();
    pending.resolve(jsonResp({ ticket: 'hidden' }));
    await settle();
    assert.equal(sockets.length, 1);

    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    assert.equal(requests, 2);
    assert.match(sockets[1].url, /\/s-b\?cols=120&rows=36$/);
    sockets[1].open();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
  } finally {
    page.close();
  }
});

// Bug it catches (F3, #3765 follow-up): switching away from tab A during reconnect backoff set A to idle,
// and ending tab B via removeSession promoted A without reconnecting it.
test('ending active tab B reconnects idle tab A promoted by removeSession', async () => {
  let sessions = [
    { id: 's-a', kind: 'shell-local', repo: 'api', label: 'tab a' },
    { id: 's-b', kind: 'shell-local', repo: 'web', label: 'tab b' },
  ];
  const timers = [];
  let nextTimerId = 1;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${sessionId}` });
      }
      if (url === '/api/terms/kill' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        sessions = sessions.filter((s) => s.id !== sessionId);
        return jsonResp({ killed: true });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      w.setTimeout = (fn, ms) => {
        const rec = { id: nextTimerId++, fn, ms, cleared: false };
        timers.push(rec);
        return rec.id;
      };
      w.clearTimeout = (id) => {
        const rec = timers.find((t) => t.id === id);
        if (rec) rec.cleared = true;
      };
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-a"]').click();
    await settle();
    await settle();
    sockets[0].open();
    // Drop A so it waits in reconnect backoff, then switch to B (cancelling A to idle).
    sockets[0].close(1006, 'drop');
    await settle();
    await settle();
    assert.equal(timers.length, 1);
    doc.querySelector('#srail-list .sitem[data-session-id="s-b"]').click();
    await settle();
    await settle();
    assert.equal(timers[0].cleared, true);
    sockets[1].open();

    // End B -> A becomes active and must automatically reconnect instead of staying idle (Ready).
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    await settle();
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-a"]').classList.contains('active'));
    assert.equal(sockets.length, 3);
    assert.match(sockets[2].url, /\/s-a\?cols=120&rows=36$/);
    sockets[2].open();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
  } finally {
    page.close();
  }
});

// Bug it catches (F3, #3765 follow-up): switching away from tab A during reconnect backoff set A to idle,
// and pruning deleted tab B in applyCapability on focus promoted A without reconnecting it.
test('pruning active tab B on focus reconnects idle tab A promoted by applyCapability', async () => {
  let sessions = [
    { id: 's-a', kind: 'shell-local', repo: 'api', label: 'tab a' },
    { id: 's-b', kind: 'shell-local', repo: 'web', label: 'tab b' },
  ];
  const timers = [];
  let nextTimerId = 1;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${sessionId}` });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      w.setTimeout = (fn, ms) => {
        const rec = { id: nextTimerId++, fn, ms, cleared: false };
        timers.push(rec);
        return rec.id;
      };
      w.clearTimeout = (id) => {
        const rec = timers.find((t) => t.id === id);
        if (rec) rec.cleared = true;
      };
    },
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-a"]').click();
    await settle();
    await settle();
    sockets[0].open();
    // Drop A so it waits in reconnect backoff, then switch to B (cancelling A to idle).
    sockets[0].close(1006, 'drop');
    await settle();
    await settle();
    assert.equal(timers.length, 1);
    doc.querySelector('#srail-list .sitem[data-session-id="s-b"]').click();
    await settle();
    await settle();
    assert.equal(timers[0].cleared, true);
    sockets[1].open();

    // B is removed elsewhere; refocus triggers loadTerms -> applyCapability -> A becomes active and reconnects.
    sessions = [sessions[0]];
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    await settle();
    await settle();
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-a"]').classList.contains('active'));
    assert.equal(sockets.length, 3);
    assert.match(sockets[2].url, /\/s-a\?cols=120&rows=36$/);
    sockets[2].open();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
  } finally {
    page.close();
  }
});

// Bug it catches (#3776, #4504): an exited Foreman pane offered only End session with no way to relaunch with --new,
// or unknown external sessions exposed Start fresh.
test('exited Foreman banner shows Start fresh and posts new:true while keeping external hidden', async () => {
  const sessions = [
    { id: 'fm-dead', kind: 'foreman', repo: 'api', cli: 'codex', label: 'api foreman (codex)', dead: true, exitStatus: 1 },
    { id: 'ext-dead', kind: 'external', repo: 'api', label: 'external pane', dead: true, exitStatus: 1 },
  ];
  const created = { id: 'fm-fresh', kind: 'foreman', repo: 'api', cli: 'codex', label: 'api foreman (codex)', new: true };
  const posts = [];
  let resolvePost = null;
  let failPost = false;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url === '/api/terms' && method === 'POST') {
        posts.push(JSON.parse(opts.body));
        if (failPost) return jsonResp({ error: 'external running' }, 409);
        return new Promise((resolve) => { resolvePost = () => resolve(jsonResp(created, 201)); });
      }
      if (url === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-fresh' });
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets } = page;
    // Unknown external exited session hides Start fresh.
    doc.querySelector('#srail-list .sitem[data-session-id="ext-dead"]').click();
    await settle();
    assert.equal(doc.getElementById('btn-banner-new').hidden, true);
    assert.equal(doc.getElementById('btn-banner-end').hidden, false);

    // Exited Foreman shows Start fresh; failure surfaces notice and keeps exited pane visible.
    doc.querySelector('#srail-list .sitem[data-session-id="fm-dead"]').click();
    await settle();
    const btn = doc.getElementById('btn-banner-new');
    assert.equal(btn.hidden, false);
    assert.equal(btn.disabled, false);

    failPost = true;
    btn.click();
    await settle();
    assert.deepEqual(posts, [{ kind: 'foreman', repo: 'api', cli: 'codex', new: true }]);
    assert.equal(btn.disabled, false);
    assert.equal(doc.getElementById('term-notice').hidden, false);
    assert.match(doc.getElementById('term-notice').textContent, /external running/);

    // Successful click disables while in flight, ignores double click, and activates the new session.
    failPost = false;
    btn.click();
    btn.click();
    assert.equal(btn.disabled, true);
    assert.equal(posts.length, 2);
    resolvePost();
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    assert.match(sockets[0].url, /\/fm-fresh\?cols=120&rows=36$/);
  } finally {
    page.close();
  }
});

// Bug it catches (#3780 slice 2): remote-only repos left shell-local enabled/selected in New terminal
// (including ?open=shell-local&repo=remote) and active shell-host sessions rendered LOCAL/local in chrome.
test('remote-only repos disable shell-local, default to shell-host, and render session.host in chrome', async () => {
  const targets = [
    { kind: 'shell-host', repo: 'remote', label: 'remote (buildbox shell)' },
    { kind: 'shell-local', repo: 'local', label: 'local shell' },
  ];
  const sessions = [
    { id: 'host-ct-1', kind: 'shell-host', repo: 'remote', host: 'buildbox', label: 'remote (buildbox shell)' },
    { id: 'ct-local-1', kind: 'shell-local', repo: 'local', label: 'local shell' },
  ];
  const page = await bootPage('https://localhost:8443/terminal?open=shell-local&repo=remote', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets, foremen: [] });
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: 'tok-host', expiresIn: 15 });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    const projSel = doc.getElementById('new-project');
    const sessionSel = doc.getElementById('new-session');
    const cliSel = doc.getElementById('new-cli');
    const whereSel = doc.getElementById('new-where');
    const localOpt = doc.getElementById('new-where-local');
    const hostOpt = doc.getElementById('new-where-host');

    // Opening ?open=shell-local&repo=remote on a remote-only repo selects Session: Shell, disables This machine, and defaults to Build host (SSH).
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(projSel.value, 'remote');
    assert.equal(sessionSel.value, 'shell');
    assert.equal(localOpt.disabled, true);
    assert.equal(localOpt.hidden, true);
    assert.equal(hostOpt.disabled, false);
    assert.equal(hostOpt.hidden, false);
    assert.equal(whereSel.value, 'shell-host');
    assert.equal(doc.getElementById('new-submit').disabled, false);

    // Switching to local-only repo re-enables This machine and hides/disables Build host (SSH).
    projSel.value = 'local';
    projSel.dispatchEvent(new w.Event('change'));
    assert.equal(localOpt.disabled, false);
    assert.equal(localOpt.hidden, false);
    assert.equal(hostOpt.disabled, true);
    assert.equal(hostOpt.hidden, true);
    assert.equal(whereSel.value, 'shell-local');

    // Switching back to remote-only repo defaults back to Build host (SSH) and disables This machine.
    projSel.value = 'remote';
    projSel.dispatchEvent(new w.Event('change'));
    assert.equal(localOpt.disabled, true);
    assert.equal(whereSel.value, 'shell-host');

    // Reopening with no openSpec after selecting Foreman + claude still defaults remote-only repo to Shell + Build host (SSH).
    sessionSel.value = 'foreman';
    sessionSel.dispatchEvent(new w.Event('change'));
    cliSel.value = 'claude';
    doc.getElementById('new-close').click();
    doc.getElementById('btn-rail-new').click();
    assert.equal(projSel.value, 'remote');
    assert.equal(sessionSel.value, 'shell');
    assert.equal(localOpt.disabled, true);
    assert.equal(whereSel.value, 'shell-host');
    doc.getElementById('new-close').click();

    // Rail headers render buildbox for remote repo and local for local repo.
    const heads = [...doc.querySelectorAll('.srail-head')].map((h) => [
      h.querySelector('.srail-name').textContent,
      h.querySelector('.srail-tag').textContent,
    ]);
    assert.deepEqual(heads, [['remote', 'buildbox'], ['local', 'local']]);

    // Activating the shell-host session renders buildbox in status bar and pane head.
    doc.querySelector('#srail-list .sitem[data-session-id="host-ct-1"]').click();
    await settle();
    assert.equal(doc.getElementById('sbar-session').textContent, 'buildbox · remote');
    assert.match(doc.querySelector('.pane[data-session-id="host-ct-1"] .pane-head').textContent, / · buildbox · remote/);

    // Activating the local session still renders LOCAL in status bar and pane head.
    doc.querySelector('#srail-list .sitem[data-session-id="ct-local-1"]').click();
    await settle();
    assert.equal(doc.getElementById('sbar-session').textContent, 'LOCAL · local');
    assert.match(doc.querySelector('.pane[data-session-id="ct-local-1"] .pane-head').textContent, / · LOCAL · local/);
  } finally {
    page.close();
  }
});

// Bug it catches (#3779 D3): finishEndKill skipped removeSession on HTTP 404 for inactive or unopened sessions,
// stranding externally killed ghost sessions in tabs and rail.
test('404 on End session removes inactive and unopened ghost sessions from tabs and rail', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'one' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'two' },
    { id: 's-3', kind: 'shell-local', repo: 'ops', label: 'three' },
    { id: 's-4', kind: 'shell-local', repo: 'db', label: 'four' },
  ];
  const killCalls = [];
  let rejectKillS4 = null;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${sessionId}`, sessionId });
      }
      if (url === '/api/terms/kill' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        killCalls.push(sessionId);
        if (sessionId === 's-4') {
          return new Promise((_, reject) => {
            rejectKillS4 = () => reject(Object.assign(new Error('not found'), { status: 404 }));
          });
        }
        return jsonResp({ error: 'not found' }, 404);
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets, adapters } = page;
    // Open s-1, s-2, and s-4, leaving s-3 unopened and s-1 active.
    doc.querySelector('#srail-list .sitem[data-session-id="s-1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    doc.querySelector('#tab-list .gtab[data-session-id="s-2"] .gtab-sel').click();
    await settle();
    await settle();
    sockets[1].open();
    doc.querySelector('#tab-list .gtab[data-session-id="s-4"] .gtab-sel').click();
    await settle();
    await settle();
    sockets[2].open();
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"] .gtab-sel').click();
    await settle();

    // 404 on unopened rail session s-3 removes it from tabs and rail without disturbing s-1.
    doc.querySelector('#srail-list .sitem[data-session-id="s-3"] .sitem-close').click();
    doc.getElementById('end-confirm').click();
    await settle();
    assert.equal(doc.getElementById('modal-end').hidden, true);
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-3"]'), null);
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-3"]'), null);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').classList.contains('active'));
    assert.equal(sockets[0].readyState, 1);

    // 404 on inactive mounted tab s-2 removes it from tabs and rail, disposes its adapter, and keeps s-1 active.
    doc.querySelector('#tab-list .gtab[data-session-id="s-2"] .gtab-close').click();
    doc.getElementById('end-confirm').click();
    await settle();
    assert.equal(doc.getElementById('modal-end').hidden, true);
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-2"]'), null);
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-2"]'), null);
    assert.equal(adapters[1].disposed, true);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').classList.contains('active'));
    assert.equal(sockets[0].readyState, 1);

    // Start End on active s-4, switch to s-1 before 404 arrives -> s-4 is non-active at completion and removed.
    doc.querySelector('#tab-list .gtab[data-session-id="s-4"] .gtab-sel').click();
    await settle();
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    doc.getElementById('end-cancel').click();
    doc.querySelector('#tab-list .gtab[data-session-id="s-1"] .gtab-sel').click();
    await settle();
    rejectKillS4();
    await settle();
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="s-4"]'), null);
    assert.equal(doc.querySelector('#srail-list .sitem[data-session-id="s-4"]'), null);
    assert.equal(adapters[2].disposed, true);
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-1"]').classList.contains('active'));
    assert.equal(sockets[0].readyState, 1);
    assert.deepEqual(killCalls, ['s-3', 's-2', 's-4']);
  } finally {
    page.close();
  }
});

// Bug it catches (#3779 D4): mobile touch selection had no Copy action in #touch-bar, or Copy sent PTY input,
// wrote empty selections, failed to report denied clipboard writes, or clobbered notices after tab switch.
test('mobile touch bar Copy copies selected terminal text with feedback and handles empty, denied, and stale writes', async () => {
  const sessions = [
    { id: 's-m1', kind: 'shell-local', repo: 'api', label: 'phone-1' },
    { id: 's-m2', kind: 'shell-local', repo: 'web', label: 'phone-2' },
  ];
  const writes = [];
  let writeMode = 'ok';
  let resolveWrite = null;
  const clipboard = {
    writeText(text) {
      writes.push(text);
      if (writeMode === 'reject') return Promise.reject(new Error('denied'));
      if (writeMode === 'pending') {
        return new Promise((resolve) => { resolveWrite = resolve; });
      }
      return Promise.resolve();
    },
  };
  const page = await bootTerminalPage({
    width: 390,
    clipboard,
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const { sessionId } = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${sessionId}`, sessionId });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc, sockets, adapters } = page;
    const moreBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="More"]');
    const copyBtn = doc.querySelector('#touch-more-sheet .touch-more-btn[data-touch-key="Copy"]');
    const ctrlBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Ctrl"]');
    const notice = doc.getElementById('term-notice');
    assert.ok(copyBtn, 'expected Copy button in #touch-more-sheet');
    assert.equal(copyBtn.disabled, true);

    doc.querySelector('#srail-list .sitem[data-session-id="s-m1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(copyBtn.disabled, false);

    // Tapping Copy with empty selection shows guidance and skips clipboard write.
    moreBtn.click();
    copyBtn.click();
    await settle();
    assert.deepEqual(writes, []);
    assert.equal(notice.hidden, false);
    assert.equal(notice.textContent, 'No text selected. Press and hold on the terminal to select text.');

    // Tapping Copy with selected text copies it, shows feedback, disarms Ctrl, and sends no PTY input.
    const sentBefore = sockets[0].sent.length;
    ctrlBtn.click();
    assert.equal(ctrlBtn.getAttribute('aria-pressed'), 'true');
    adapters[0].selectedText = 'hello from touch';
    moreBtn.click();
    copyBtn.click();
    await settle();
    assert.deepEqual(writes, ['hello from touch']);
    assert.equal(notice.textContent, 'Copied selected text.');
    assert.equal(ctrlBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(sockets[0].sent.length, sentBefore);

    // Rejected clipboard write shows error notice.
    writeMode = 'reject';
    adapters[0].selectedText = 'denied text';
    moreBtn.click();
    copyBtn.click();
    await settle();
    assert.equal(notice.textContent, 'Clipboard write is unavailable. Allow clipboard access and try again.');

    // Stale async clipboard completion after switching tabs does not overwrite the new tab's notice.
    writeMode = 'pending';
    adapters[0].selectedText = 'stale text';
    moreBtn.click();
    copyBtn.click();
    await settle();
    doc.getElementById('term-next').click();
    await settle();
    await settle();
    sockets[1].open();
    doc.querySelector('#term-notice-text').textContent = 'current tab notice';
    resolveWrite();
    await settle();
    assert.equal(notice.textContent, 'current tab notice');

    // Missing clipboard API shows unavailable notice without throwing.
    Object.defineProperty(page.w.navigator, 'clipboard', { configurable: true, value: undefined });
    adapters[1].selectedText = 'no api text';
    moreBtn.click();
    copyBtn.click();
    await settle();
    assert.equal(notice.textContent, 'Clipboard write is unavailable. Allow clipboard access and try again.');
  } finally {
    page.close();
  }
});

function makeTouchBarFetch() {
  const sessions = [
    { id: 's-k1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-k2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  return (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      const { sessionId } = JSON.parse(opts.body);
      return jsonResp({ ticket: `tok-${sessionId}`, sessionId });
    }
    if (url.endsWith('/history?lines=2000') && method === 'GET') {
      return jsonResp({ lines: ['line 1'], alternateOn: false });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  };
}

// Bug it catches (#3830): tapping #touch-bar buttons on phone viewports unconditionally focused
// term.textarea with inputmode unset, popping up the mobile soft keyboard with no keyboard toggle.
test('phone viewport defaults inputMode to none, skips touch-bar focus while Keyboard is off, and toggles cleanly', async () => {
  // Phone viewport (390px): defaults inputMode='none', skips focusEntry on Ctrl/Esc/arrows while off,
  // raises keyboard on toggle on, preserves Ctrl across Keyboard toggle, blurs on toggle off, and resets on History/tab switch.
  const phone = await bootTerminalPage({ width: 390, fetchHandler: makeTouchBarFetch() });
  try {
    const { doc, sockets, adapters } = phone;
    const keyBtn = (id) => doc.querySelector(`#touch-bar .touch-key[data-touch-key="${id}"]`);
    const kbdBtn = keyBtn('Keyboard');
    const ctrlBtn = keyBtn('Ctrl');
    assert.ok(kbdBtn, 'expected Keyboard toggle button in #touch-bar');
    assert.equal(doc.querySelector('#touch-bar .touch-key'), kbdBtn, 'Keyboard toggle should be first in #touch-bar for 390px visibility');
    assert.equal(kbdBtn.disabled, true);
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');

    doc.querySelector('#srail-list .sitem[data-session-id="s-k1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(kbdBtn.disabled, false);
    assert.equal(adapters[0].inputMode, 'none');

    // Tapping Ctrl, Esc, Tab, and arrows with Keyboard off does not call focusEntry.
    const focusBefore = adapters[0].focusCalls;
    ctrlBtn.click();
    assert.equal(ctrlBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].focusCalls, focusBefore);
    keyBtn('Esc').click();
    keyBtn('Tab').click();
    keyBtn('Up').click();
    assert.equal(adapters[0].focusCalls, focusBefore);
    assert.equal(adapters[0].inputMode, 'none');

    // Arm Ctrl, then toggle Keyboard on -> inputMode switches to 'text', focuses textarea, and keeps Ctrl armed.
    ctrlBtn.click();
    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.ok(kbdBtn.classList.contains('on'));
    assert.equal(adapters[0].inputMode, 'text');
    assert.equal(adapters[0].focusCalls, focusBefore + 1);
    assert.equal(ctrlBtn.getAttribute('aria-pressed'), 'true');
    adapters[0].emitInput('c');
    assert.equal(JSON.parse(sockets[0].sent.at(-1)).data, '\x03');

    // While Keyboard is on, tapping Ctrl/Esc preserves focus for typing.
    ctrlBtn.click();
    assert.equal(adapters[0].focusCalls, focusBefore + 2);
    keyBtn('Esc').click();
    assert.equal(adapters[0].focusCalls, focusBefore + 3);

    // Turning Keyboard off switches inputMode back to 'none' and blurs textarea.
    const blursBefore = adapters[0].blurCalls;
    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[0].inputMode, 'none');
    assert.equal(adapters[0].blurCalls, blursBefore + 1);

    // Opening History while Keyboard is on resets toggle to off and inputMode to 'none' so closing does not pop keyboard.
    kbdBtn.click();
    assert.equal(adapters[0].inputMode, 'text');
    doc.getElementById('btn-history').click();
    await settle();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(adapters[0].inputMode, 'none');
    doc.getElementById('btn-history-close').click();
    assert.equal(adapters[0].inputMode, 'none');

    // Switching tabs resets Keyboard toggle and leaves the previous tab at inputMode='none'.
    kbdBtn.click();
    assert.equal(adapters[0].inputMode, 'text');
    doc.getElementById('term-next').click();
    await settle();
    await settle();
    sockets[1].open();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(adapters[0].inputMode, 'none');
    assert.equal(adapters[1].inputMode, 'none');
  } finally {
    phone.close();
  }
});

// Bug it catches (#3830): wide coarse-pointer tablets did not default inputMode to none or react to pointer media query changes.
test('coarse-pointer tablet viewport defaults inputMode to none, skips focus, and updates on pointer change', async () => {
  // Coarse-pointer tablet (1024px): defaults inputMode='none', skips focus, and responds to pointer media query change.
  let coarse = true;
  const mqListeners = new Set();
  const tablet = await bootTerminalPage({
    width: 1024,
    fetchHandler: makeTouchBarFetch(),
    setup: (w) => {
      w.matchMedia = (q) => ({
        get matches() { return q === '(pointer: coarse)' ? coarse : false; },
        addEventListener(type, fn) { if (type === 'change' && q === '(pointer: coarse)') mqListeners.add(fn); },
        removeEventListener(type, fn) { if (type === 'change' && q === '(pointer: coarse)') mqListeners.delete(fn); },
      });
    },
  });
  try {
    const { doc, sockets, adapters, w } = tablet;
    doc.querySelector('#srail-list .sitem[data-session-id="s-k1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(adapters[0].inputMode, 'none');
    const focusBefore = adapters[0].focusCalls;
    doc.querySelector('#touch-bar .touch-key[data-touch-key="Ctrl"]').click();
    assert.equal(adapters[0].focusCalls, focusBefore);

    // Switching from coarse to fine pointer resets inputMode to '' and preserves desktop focus behavior.
    coarse = false;
    for (const fn of [...mqListeners]) fn({ matches: false });
    assert.equal(adapters[0].inputMode, '');
    doc.querySelector('#touch-bar .touch-key[data-touch-key="Ctrl"]').click();
    assert.equal(adapters[0].focusCalls, focusBefore + 1);

    // pagehide removes the pointer media query listener.
    w.dispatchEvent(new w.Event('pagehide'));
    assert.equal(mqListeners.size, 0);
  } finally {
    tablet.close();
  }
});

// Bug it catches (#3830): desktop fine-pointer viewports must keep inputmode unset and keep focusEntry on touch-bar clicks.
test('desktop fine-pointer viewport keeps inputMode empty and focuses on touch-bar clicks', async () => {
  // Desktop viewport (1280px, fine pointer): keeps inputMode='' and preserves focusEntry on handleTouchKeyClick().
  const desktop = await bootTerminalPage({ width: 1280, fetchHandler: makeTouchBarFetch() });
  try {
    const { doc, sockets, adapters } = desktop;
    doc.querySelector('#srail-list .sitem[data-session-id="s-k1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(adapters[0].inputMode, '');
    const focusBefore = adapters[0].focusCalls;
    doc.querySelector('#touch-bar .touch-key[data-touch-key="Ctrl"]').click();
    assert.equal(adapters[0].focusCalls, focusBefore + 1);
    doc.querySelector('#touch-bar .touch-key[data-touch-key="Esc"]').click();
    assert.equal(adapters[0].focusCalls, focusBefore + 2);
  } finally {
    desktop.close();
  }
});

// Bug it catches (#3930 D4): blurring term.textarea (e.g. iOS Done) left keyboardOpen true and inputMode='text',
// or left the onBlur listener subscribed after dispose.
test('phone viewport resets keyboardOpen on active textarea blur, ignores inactive blur, and unsubscribes on dispose', async () => {
  const phone = await bootTerminalPage({ width: 390, fetchHandler: makeTouchBarFetch() });
  try {
    const { w, doc, sockets, adapters } = phone;
    const kbdBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Keyboard"]');
    doc.querySelector('#srail-list .sitem[data-session-id="s-k1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(adapters[0].blurListeners, 1);

    // Mount a second session tab so s-k1 becomes inactive.
    doc.getElementById('term-next').click();
    await settle();
    await settle();
    sockets[1].open();
    assert.equal(adapters[1].blurListeners, 1);

    // Open Keyboard on active s-k2, then blur inactive s-k1 -> keyboardOpen stays on.
    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[1].inputMode, 'text');
    adapters[0].emitBlur();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.ok(kbdBtn.classList.contains('on'));
    assert.equal(adapters[1].inputMode, 'text');

    // Blur active s-k2 -> resets keyboardOpen off, aria-pressed/on off, and inputMode back to 'none'.
    const modeCallsAfterOpen = adapters[1].setInputModeCalls.length;
    adapters[1].emitBlur();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[1].inputMode, 'none');

    // Blur while already closed is a no-op.
    const modeCallsAfterBlur = adapters[1].setInputModeCalls.length;
    adapters[1].emitBlur();
    assert.equal(adapters[1].setInputModeCalls.length, modeCallsAfterBlur);
    assert.ok(modeCallsAfterBlur > modeCallsAfterOpen);

    // Unloading disposes entries and unsubscribes onBlur.
    w.dispatchEvent(new w.Event('pagehide'));
    assert.equal(adapters[0].blurListeners, 0);
    assert.equal(adapters[1].blurListeners, 0);
  } finally {
    phone.close();
  }
});

// Bug it catches (#3930 D4): parent keyboard-closed signal (e.g. Android Back) left keyboardOpen true and inputMode='text'.
test('embedded phone /terminal resets keyboardOpen on trusted conveyor-term-keyboard-closed message', async () => {
  const parentWin = { postMessage() {} };
  const phone = await bootTerminalPage({
    width: 390,
    fetchHandler: makeTouchBarFetch(),
    setup: (w) => {
      Object.defineProperty(w, 'self', { configurable: true, value: {} });
      Object.defineProperty(w, 'parent', { configurable: true, value: parentWin });
    },
  });
  try {
    const { w, doc, sockets, adapters } = phone;
    const kbdBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Keyboard"]');
    doc.querySelector('#srail-list .sitem[data-session-id="s-k1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();

    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');

    const send = (data, origin = 'https://localhost:8443', source = parentWin) => {
      w.dispatchEvent(new w.MessageEvent('message', { data, origin, source }));
    };
    send({ type: 'conveyor-term-keyboard-closed' }, 'https://evil.example', parentWin);
    send({ type: 'conveyor-term-keyboard-closed' }, 'https://localhost:8443', {});
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(adapters[0].inputMode, 'text');

    send({ type: 'conveyor-term-keyboard-closed' });
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(kbdBtn.classList.contains('on'), false);
    assert.equal(adapters[0].inputMode, 'none');
  } finally {
    phone.close();
  }
});

// Bug it catches (#3930 D4): mousedown on #touch-bar blurred term.textarea before click while keyboardOpen was true,
// resetting on blur and immediately reopening on click (or bouncing the keyboard on touch keys).
test('#touch-bar mousedown prevents default only for enabled touch keys while keyboardOpen is true', async () => {
  const phone = await bootTerminalPage({ width: 390, fetchHandler: makeTouchBarFetch() });
  try {
    const { w, doc, sockets, adapters } = phone;
    const touchBar = doc.getElementById('touch-bar');
    const kbdBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Keyboard"]');
    const ctrlBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Ctrl"]');
    const tabBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Tab"]');
    doc.querySelector('#srail-list .sitem[data-session-id="s-k1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();

    const fireMouseDown = (el) => {
      const ev = new w.MouseEvent('mousedown', { bubbles: true, cancelable: true });
      el.dispatchEvent(ev);
      return ev.defaultPrevented;
    };

    // With keyboardOpen=false, mousedown is not prevented.
    assert.equal(fireMouseDown(kbdBtn), false);
    assert.equal(fireMouseDown(ctrlBtn), false);

    // With keyboardOpen=true, enabled .touch-key prevents default; background and disabled button do not.
    kbdBtn.click();
    assert.equal(adapters[0].inputMode, 'text');
    assert.equal(fireMouseDown(kbdBtn), true);
    assert.equal(fireMouseDown(ctrlBtn), true);
    assert.equal(fireMouseDown(touchBar), false);
    tabBtn.disabled = true;
    assert.equal(fireMouseDown(tabBtn), false);
    tabBtn.disabled = false;

    // Clicking Keyboard off after prevented mousedown stays closed cleanly.
    kbdBtn.click();
    assert.equal(kbdBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(adapters[0].inputMode, 'none');
  } finally {
    phone.close();
  }
});

// Bug it catches (#3930 D4): non-Keyboard controls (rail/tab click, Reconnect, Send key, History/Find/modal close)
// called focusEntry() unconditionally on touch viewports while keyboardOpen was false.
test('phone viewport gates focusEntry while keyboardOpen is false and falls back to opener buttons', async () => {
  const parentWin = { postMessage() {} };
  const phone = await bootTerminalPage({
    width: 390,
    fetchHandler: makeTouchBarFetch(),
    setup: (w) => {
      Object.defineProperty(w, 'self', { configurable: true, value: {} });
      Object.defineProperty(w, 'parent', { configurable: true, value: parentWin });
    },
  });
  try {
    const { w, doc, sockets, adapters } = phone;

    // Rail click connects s-k1 without focusing term.textarea.
    doc.querySelector('#srail-list .sitem[data-session-id="s-k1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(adapters[0].inputMode, 'none');
    assert.equal(adapters[0].focusCalls, 0);

    // Next connects s-k2 without focusing term.textarea.
    doc.getElementById('term-next').click();
    await settle();
    await settle();
    sockets[1].open();
    assert.equal(adapters[1].focusCalls, 0);

    // Reconnect does not focus term.textarea.
    doc.getElementById('btn-sbar-disconnect').click();
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    sockets[2].open();
    assert.equal(doc.getElementById('banner-disc').hidden, true);
    assert.equal(adapters[1].focusCalls, 0);

    // Send key sends bytes without focusing term.textarea.
    doc.querySelector('.sendkey-btn[data-key="Esc"]').click();
    assert.equal(JSON.parse(sockets[2].sent.at(-1)).data, '\x1b');
    assert.equal(adapters[1].focusCalls, 0);

    // History close skips focusEntry and focuses #btn-history.
    doc.getElementById('btn-history').click();
    await settle();
    doc.getElementById('btn-history-close').click();
    assert.equal(adapters[1].focusCalls, 0);
    assert.equal(doc.activeElement, doc.getElementById('btn-history'));

    // Find close skips focusEntry and focuses #btn-find.
    doc.getElementById('btn-find').click();
    doc.getElementById('btn-find-close').click();
    assert.equal(adapters[1].focusCalls, 0);
    assert.equal(doc.activeElement, doc.getElementById('btn-find'));

    // Modal close with no visible opener skips focusEntry and falls back to #btn-new.
    doc.activeElement.blur();
    w.dispatchEvent(new w.MessageEvent('message', {
      data: { type: 'conveyor-term-open', open: 'foreman' },
      origin: 'https://localhost:8443',
      source: parentWin,
    }));
    assert.equal(doc.getElementById('modal-new').hidden, false);
    doc.getElementById('new-cancel').click();
    assert.equal(adapters[1].focusCalls, 0);
    assert.equal(doc.activeElement, doc.getElementById('btn-new'));
  } finally {
    phone.close();
  }
});

// Bug it catches (#3836): picking Fast lane in Session failed to update state.newKind, hide shell-host,
// update the Fast lane note, or submit {kind: 'lane-fast', repo, cli} to /api/terms.
test('New terminal Session field picks Fast lane, updates options and note, and posts lane-fast', async () => {
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
    { kind: 'shell-host', repo: 'api', label: 'api (buildbox shell)' },
  ];
  const created = { id: 's-new-lf', kind: 'lane-fast', repo: 'api', cli: 'codex', label: 'api fast lane (codex)' };
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [] });
    }
    if (url === '/api/terms' && method === 'POST') {
      posted.push(JSON.parse(opts.body));
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: 'tok-new-lf' });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    doc.getElementById('btn-new').click();
    const sessionSel = doc.getElementById('new-session');
    const cliSel = doc.getElementById('new-cli');
    const whereRow = doc.getElementById('new-where-row');
    assert.equal(sessionSel.value, 'foreman');
    assert.equal(whereRow.hidden, true);
    assert.deepEqual([...cliSel.options].map((o) => o.value), ['claude', 'codex', 'opencode', 'antigravity']);

    cliSel.value = 'codex';
    cliSel.dispatchEvent(new w.Event('change'));
    sessionSel.value = 'lane-fast';
    sessionSel.dispatchEvent(new w.Event('change'));
    assert.equal(whereRow.hidden, true);
    assert.equal(cliSel.value, 'codex');
    assert.match(doc.getElementById('new-choice-title').textContent, /Fast lane · Codex/);
    assert.match(doc.getElementById('new-choice-desc').textContent, /Fast lane worktree/);
    assert.equal(doc.getElementById('new-cli-note').hidden, true);

    // Closing resets Session back to Foreman so the next open does not carry Fast lane over.
    doc.getElementById('new-close').click();
    assert.equal(sessionSel.value, 'foreman');
    doc.getElementById('btn-new').click();
    assert.equal(sessionSel.value, 'foreman');
    assert.equal(whereRow.hidden, true);

    sessionSel.value = 'lane-fast';
    sessionSel.dispatchEvent(new w.Event('change'));
    cliSel.value = 'codex';
    cliSel.dispatchEvent(new w.Event('change'));
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.deepEqual(posted, [{ kind: 'lane-fast', repo: 'api', cli: 'codex' }]);
  } finally {
    page.close();
  }
});

// Bug it catches (#3853): picking Research lane hid/disabled other CLIs, omitted the selected CLI's models,
// offered "CLI default" for Research lane, failed to preselect lanes.research.model or first model, or sent stale cli/model.
test('New terminal Session field picks Research lane, enables all four CLIs, populates Model list, and posts selected cli and model', async () => {
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
    { kind: 'shell-host', repo: 'api', label: 'api (buildbox shell)' },
  ];
  const models = {
    api: {
      claude: ['claude-sonnet-5-5', 'claude-opus-5-5'],
      codex: ['cx-fast', 'cx-deep'],
      opencode: ['opencode:p/m1', 'opencode:p/m2'],
      antigravity: ['gem-1'],
    },
  };
  const created = { id: 's-new-lr', kind: 'lane-research', repo: 'api', cli: 'codex', model: 'cx-deep', label: 'api research lane' };
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets,
        foremen: [],
        researchClis: { api: 'opencode' },
        researchModels: { api: 'opencode:p/m2' },
        models,
      });
    }
    if (url === '/api/terms' && method === 'POST') {
      posted.push(JSON.parse(opts.body));
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: 'tok-new-lr' });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    doc.getElementById('btn-new').click();
    const sessionSel = doc.getElementById('new-session');
    const cliSel = doc.getElementById('new-cli');
    const modelRow = doc.getElementById('new-model-row');
    const modelSel = doc.getElementById('new-model');
    sessionSel.value = 'lane-research';
    sessionSel.dispatchEvent(new w.Event('change'));
    assert.equal(cliSel.value, 'opencode');
    assert.equal(cliSel.disabled, false);
    assert.deepEqual([...cliSel.options].map((o) => o.value), ['claude', 'codex', 'opencode', 'antigravity']);
    // Research lane omits "CLI default" and selects lanes.research.model when allowed.
    assert.equal(modelRow.hidden, false);
    assert.equal(modelSel.disabled, false);
    assert.deepEqual([...modelSel.options].map((o) => o.value), ['opencode:p/m1', 'opencode:p/m2']);
    assert.equal(modelSel.value, 'opencode:p/m2');
    assert.match(doc.getElementById('new-choice-title').textContent, /Research lane · OpenCode/);
    assert.equal(doc.getElementById('new-cli-note').hidden, true);

    // Switching CLI keeps Research lane, updates summary/note/models, and picks the first model when researchModel is absent.
    cliSel.value = 'codex';
    cliSel.dispatchEvent(new w.Event('change'));
    assert.deepEqual([...modelSel.options].map((o) => o.value), ['cx-fast', 'cx-deep']);
    assert.equal(modelSel.value, 'cx-fast');
    assert.match(doc.getElementById('new-choice-title').textContent, /Research lane · Codex/);
    assert.match(doc.getElementById('new-choice-desc').textContent, /Research lane with Codex/i);
    assert.equal(doc.getElementById('new-cli-note').hidden, true);

    modelSel.value = 'cx-deep';
    modelSel.dispatchEvent(new w.Event('change'));
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.deepEqual(posted, [{ kind: 'lane-research', repo: 'api', cli: 'codex', model: 'cx-deep' }]);
  } finally {
    page.close();
  }
});

// Bug it catches (#3853 E1): in Research lane, picking a CLI with no allowed models (such as codex on the default pack)
// left Start terminal enabled and submitted no model, causing prepare() to fail against lanes.research.model.
test('Research lane disables Start terminal and blocks submit when the selected CLI has no allowed models', async () => {
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets,
        foremen: [],
        researchClis: { api: 'claude' },
        researchModels: { api: 'claude-sonnet-5-5' },
        models: { api: { claude: ['claude-sonnet-5-5'], codex: [], opencode: [], antigravity: [] } },
      });
    }
    if (url === '/api/terms' && method === 'POST') {
      posted.push(JSON.parse(opts.body));
      return jsonResp({ id: 's-ok', ...JSON.parse(opts.body), label: 'ok' }, 201);
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    const sessionSel = doc.getElementById('new-session');
    const cliSel = doc.getElementById('new-cli');
    const modelSel = doc.getElementById('new-model');
    const submitBtn = doc.getElementById('new-submit');
    const noteEl = doc.getElementById('new-cli-note');
    const errEl = doc.getElementById('new-error');
    const change = (el, v) => { el.value = v; el.dispatchEvent(new w.Event('change')); };

    doc.getElementById('btn-new').click();
    change(sessionSel, 'lane-research');
    assert.equal(cliSel.value, 'claude');
    assert.equal(modelSel.value, 'claude-sonnet-5-5');
    assert.equal(modelSel.disabled, false);
    assert.equal(submitBtn.disabled, false);

    // Switching to Codex (empty model list) disables Model and Start terminal and explains what to do.
    change(cliSel, 'codex');
    assert.deepEqual([...modelSel.options], []);
    assert.equal(modelSel.value, '');
    assert.equal(modelSel.disabled, true);
    assert.equal(submitBtn.disabled, true);
    assert.match(noteEl.textContent, /No models are listed for codex/i);
    assert.match(noteEl.textContent, /Pick another CLI/i);
    assert.match(noteEl.textContent, /conveyor\.sh clis/);
    assert.doesNotMatch(noteEl.textContent, /\.conveyor\/project\.json/);

    // Direct form submission still refuses to POST without a model.
    doc.getElementById('form-new').dispatchEvent(new w.Event('submit', { bubbles: true, cancelable: true }));
    await settle();
    assert.deepEqual(posted, []);
    assert.equal(errEl.hidden, false);
    assert.match(errEl.textContent, /No models are listed/i);
    assert.match(errEl.textContent, /conveyor\.sh clis/);
    assert.equal(submitBtn.disabled, true);

    // Switching back to Claude restores the configured model and re-enables Start terminal.
    change(cliSel, 'claude');
    assert.equal(modelSel.disabled, false);
    assert.equal(modelSel.value, 'claude-sonnet-5-5');
    assert.equal(submitBtn.disabled, false);

    // Switching from Research lane (codex, no models) to Foreman re-enables Model (CLI default) and Start terminal.
    change(cliSel, 'codex');
    assert.equal(submitBtn.disabled, true);
    change(sessionSel, 'foreman');
    assert.equal(modelSel.disabled, false);
    assert.equal(modelSel.value, '');
    assert.equal(submitBtn.disabled, false);
  } finally {
    page.close();
  }
});

// Bug it catches (#3853): Foreman or Fast lane omitted "CLI default", leaked model on shells or default selection,
// failed to post a chosen model, or kept a stale model after closing #modal-new.
test('New terminal Model offers CLI default for Foreman and Fast lane, posts selected model, hides for shells, and resets on close', async () => {
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
    { kind: 'shell-host', repo: 'api', label: 'api (buildbox shell)' },
  ];
  const models = { api: { claude: ['cl-1', 'cl-2'], codex: ['cx-1'], opencode: [], antigravity: ['gem-1'] } };
  const posted = [];
  let seq = 0;
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [], models });
    }
    if (url === '/api/terms' && method === 'POST') {
      const body = JSON.parse(opts.body);
      posted.push(body);
      seq += 1;
      return jsonResp({ id: `s-mdl-${seq}`, ...body, label: `mdl ${seq}` }, 201);
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: `tok-mdl-${seq}` });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    const btnNew = doc.getElementById('btn-rail-new');
    const sessionSel = doc.getElementById('new-session');
    const cliSel = doc.getElementById('new-cli');
    const modelRow = doc.getElementById('new-model-row');
    const modelSel = doc.getElementById('new-model');
    const change = (el, v) => { el.value = v; el.dispatchEvent(new w.Event('change')); };
    const submit = () => findButton(doc, 'Start terminal').click();

    // Shells hide and disable Model.
    btnNew.click();
    change(sessionSel, 'shell');
    assert.equal(modelRow.hidden, true);
    assert.equal(modelSel.disabled, true);
    change(doc.getElementById('new-where'), 'shell-host');
    assert.equal(modelRow.hidden, true);
    assert.equal(modelSel.disabled, true);

    // Foreman + Claude defaults to CLI default (omits model), then sends picked model.
    change(sessionSel, 'foreman');
    change(cliSel, 'claude');
    assert.equal(modelRow.hidden, false);
    assert.equal(modelSel.disabled, false);
    assert.deepEqual([...modelSel.options].map((o) => [o.value, o.textContent]), [
      ['', 'CLI default'], ['cl-1', 'cl-1'], ['cl-2', 'cl-2'],
    ]);
    assert.equal(modelSel.value, '');
    submit();
    await settle();
    await settle();

    btnNew.click();
    change(cliSel, 'claude');
    change(modelSel, 'cl-2');
    doc.getElementById('new-close').click();
    btnNew.click();
    change(cliSel, 'claude');
    assert.equal(modelSel.value, '');
    change(modelSel, 'cl-1');
    submit();
    await settle();
    await settle();

    // Fast lane + Codex offers CLI default and posts selected model.
    btnNew.click();
    change(sessionSel, 'lane-fast');
    change(cliSel, 'codex');
    assert.deepEqual([...modelSel.options].map((o) => [o.value, o.textContent]), [
      ['', 'CLI default'], ['cx-1', 'cx-1'],
    ]);
    change(modelSel, 'cx-1');
    submit();
    await settle();
    await settle();

    assert.deepEqual(posted, [
      { kind: 'foreman', repo: 'api', cli: 'claude' },
      { kind: 'foreman', repo: 'api', cli: 'claude', model: 'cl-1' },
      { kind: 'lane-fast', repo: 'api', cli: 'codex', model: 'cx-1' },
    ]);
  } finally {
    page.close();
  }
});

// Bug it catches (#3861): picking a model in New terminal did not populate the Effort field with that model's efforts,
// did not hide/disable Effort when "CLI default" was picked, or failed to include/omit effort in the POST body.
test('New terminal Effort fills from the selected model and hides on CLI default', async () => {
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const models = {
    api: { claude: ['cl-1'], codex: ['cx-1'], opencode: [], antigravity: ['gemini-4-neon', 'gemini-plain'] },
  };
  const efforts = {
    claude: { 'cl-1': ['low', 'medium', 'high'] },
    codex: { 'cx-1': ['low', 'high'] },
    antigravity: {
      'gemini-4-neon': ['low', 'high'],
      'gemini-plain': ['low', 'medium', 'high', 'xhigh', 'max'],
    },
  };
  const posted = [];
  let seq = 0;
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({
        mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [], models, efforts,
      });
    }
    if (url === '/api/terms' && method === 'POST') {
      const body = JSON.parse(opts.body);
      posted.push(body);
      seq += 1;
      return jsonResp({ id: `s-eff-${seq}`, ...body, label: `eff ${seq}` }, 201);
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: `tok-eff-${seq}` });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    const cliSel = doc.getElementById('new-cli');
    const modelSel = doc.getElementById('new-model');
    const effortRow = doc.getElementById('new-effort-row');
    const effortSel = doc.getElementById('new-effort');
    const change = (el, v) => { el.value = v; el.dispatchEvent(new w.Event('change')); };
    const submit = () => findButton(doc, 'Start terminal').click();

    doc.getElementById('btn-rail-new').click();
    change(cliSel, 'antigravity');
    // Model starts on CLI default -> Effort stays hidden and disabled.
    assert.equal(modelSel.value, '');
    assert.equal(effortRow.hidden, true);
    assert.equal(effortSel.disabled, true);

    // Picking gemini-4-neon fills Effort with its slug efforts (low, high).
    change(modelSel, 'gemini-4-neon');
    assert.equal(effortRow.hidden, false);
    assert.equal(effortSel.disabled, false);
    assert.deepEqual([...effortSel.options].map((o) => [o.value, o.textContent]), [
      ['', 'CLI default'], ['low', 'low'], ['high', 'high'],
    ]);
    change(effortSel, 'high');
    submit();
    await settle();
    await settle();

    // Switching back to CLI default hides and clears Effort; picking gemini-plain shows its own efforts.
    doc.getElementById('btn-rail-new').click();
    change(cliSel, 'antigravity');
    change(modelSel, 'gemini-4-neon');
    change(effortSel, 'high');
    change(modelSel, '');
    assert.equal(effortRow.hidden, true);
    assert.equal(effortSel.disabled, true);
    assert.equal(effortSel.value, '');
    change(modelSel, 'gemini-plain');
    assert.equal(effortRow.hidden, false);
    assert.deepEqual([...effortSel.options].map((o) => o.value), ['', 'low', 'medium', 'high', 'xhigh', 'max']);
    submit();
    await settle();
    await settle();

    assert.deepEqual(posted, [
      { kind: 'foreman', repo: 'api', cli: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
      { kind: 'foreman', repo: 'api', cli: 'antigravity', model: 'gemini-plain' },
    ]);
  } finally {
    page.close();
  }
});

// Bug it catches (#3836): ?open=lane-research did not sync the Session select to Research lane.
test('?open=lane-research&repo= selects Research lane in New terminal Session field', async () => {
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const page = await bootPage('https://localhost:8443/terminal?open=lane-research&repo=api', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets,
        foremen: [],
        researchClis: { api: 'claude' },
      });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { doc } = page;
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-session').value, 'lane-research');
    assert.equal(doc.getElementById('new-cli').value, 'claude');
  } finally {
    page.close();
  }
});

// Bug it catches (#3836, #4551 slice 3): Session: Shell + Where: This machine must post shell-local without cli.
test('New terminal Session field keeps Shell + This machine posting shell-local without cli', async () => {
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const created = { id: 's-new-sh', kind: 'shell-local', repo: 'api', label: 'api shell' };
  const posted = [];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [] });
    }
    if (url === '/api/terms' && method === 'POST') {
      posted.push(JSON.parse(opts.body));
      return jsonResp(created, 201);
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: 'tok-new-sh' });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    doc.getElementById('btn-new').click();
    const sessionSel = doc.getElementById('new-session');
    const whereSel = doc.getElementById('new-where');
    sessionSel.value = 'shell';
    sessionSel.dispatchEvent(new w.Event('change'));
    whereSel.value = 'shell-local';
    whereSel.dispatchEvent(new w.Event('change'));
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.deepEqual(posted, [{ kind: 'shell-local', repo: 'api' }]);
  } finally {
    page.close();
  }
});

// Bug it catches (#3836): a 409 missing-worktree refusal for Fast lane closed the modal or hid the error message.
test('New terminal shows 409 error in #new-error and stays open when Fast lane start is refused', async () => {
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const refusal = 'Fast lane worktree for api is missing. Run conveyor.sh lane create in its checkout.';
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [] });
    }
    if (url === '/api/terms' && method === 'POST') {
      return jsonResp(refusal, 409);
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    doc.getElementById('btn-new').click();
    const sessionSel = doc.getElementById('new-session');
    sessionSel.value = 'lane-fast';
    sessionSel.dispatchEvent(new w.Event('change'));
    findButton(doc, 'Start terminal').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('modal-new').hidden, false);
    assert.equal(doc.getElementById('new-error').hidden, false);
    assert.equal(doc.getElementById('new-error').textContent, refusal);
    assert.equal(doc.getElementById('new-submit').disabled, false);
  } finally {
    page.close();
  }
});

// Bug it catches (#3839): New terminal Mode field did not default to Auto, omitted mode:'yolo' on YOLO-capable agent
// sessions (foreman claude, lane-fast, lane-research), or failed to hide/disable/reset Mode and omit mode on shells or non-Claude Foremen.
test('New terminal Mode defaults to Auto, posts mode yolo for agent sessions, and hides/omits mode for shells', async () => {
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
    { kind: 'shell-host', repo: 'api', label: 'api (buildbox shell)' },
  ];
  const posted = [];
  let seq = 0;
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets,
        foremen: [],
        researchClis: { api: 'opencode' },
        models: { api: { opencode: ['opencode:p/m'] } },
      });
    }
    if (url === '/api/terms' && method === 'POST') {
      const body = JSON.parse(opts.body);
      posted.push(body);
      seq += 1;
      return jsonResp({ id: `s-mode-${seq}`, ...body, label: `mode ${seq}` }, 201);
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: `tok-mode-${seq}` });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    const btnNew = doc.getElementById('btn-rail-new');
    const sessionSel = doc.getElementById('new-session');
    const cliSel = doc.getElementById('new-cli');
    const whereSel = doc.getElementById('new-where');
    const modeRow = doc.getElementById('new-mode-row');
    const modeSel = doc.getElementById('new-mode');
    const submit = () => findButton(doc, 'Start terminal').click();
    const change = (el, value) => {
      el.value = value;
      el.dispatchEvent(new w.Event('change'));
    };

    // Shell + This machine hides/disables Mode and omits mode from POST body.
    btnNew.click();
    change(sessionSel, 'shell');
    assert.deepEqual([...modeSel.options].map((o) => [o.value, o.textContent]), [['auto', 'Auto'], ['yolo', 'YOLO']]);
    assert.equal(modeSel.value, 'auto');
    assert.equal(whereSel.value, 'shell-local');
    assert.equal(modeRow.hidden, true);
    assert.equal(modeSel.disabled, true);
    submit();
    await settle();
    await settle();

    // Shell + Build host (SSH) hides/disables Mode and omits mode from POST body.
    btnNew.click();
    change(sessionSel, 'shell');
    change(whereSel, 'shell-host');
    assert.equal(modeRow.hidden, true);
    assert.equal(modeSel.disabled, true);
    submit();
    await settle();
    await settle();

    // Foreman + Claude Code shows Mode, defaults to Auto, and posts mode: 'yolo'.
    btnNew.click();
    change(cliSel, 'claude');
    assert.equal(modeRow.hidden, false);
    assert.equal(modeSel.disabled, false);
    assert.equal(modeSel.value, 'auto');
    change(modeSel, 'yolo');
    submit();
    await settle();
    await settle();

    // Foreman + non-Claude CLIs hide/disable Mode, reset YOLO back to Auto, and omit mode from POST body.
    for (const cli of ['codex', 'opencode', 'antigravity']) {
      btnNew.click();
      change(cliSel, 'claude');
      change(modeSel, 'yolo');
      change(cliSel, cli);
      assert.equal(modeRow.hidden, true);
      assert.equal(modeSel.disabled, true);
      assert.equal(modeSel.value, 'auto');
      submit();
      await settle();
      await settle();
    }

    // Fast lane shows only agent CLIs and Codex posts mode: 'yolo'.
    btnNew.click();
    change(sessionSel, 'lane-fast');
    assert.deepEqual([...cliSel.options].map((o) => o.value), ['claude', 'codex', 'opencode', 'antigravity']);
    change(cliSel, 'codex');
    assert.equal(modeRow.hidden, false);
    assert.equal(modeSel.disabled, false);
    assert.equal(modeSel.value, 'auto');
    change(modeSel, 'yolo');
    submit();
    await settle();
    await settle();

    // Research lane + configured OpenCode shows Mode and posts mode: 'yolo'.
    btnNew.click();
    change(sessionSel, 'lane-research');
    assert.equal(cliSel.value, 'opencode');
    assert.equal(modeRow.hidden, false);
    assert.equal(modeSel.disabled, false);
    assert.equal(modeSel.value, 'auto');
    change(modeSel, 'yolo');
    submit();
    await settle();
    await settle();

    assert.deepEqual(posted, [
      { kind: 'shell-local', repo: 'api' },
      { kind: 'shell-host', repo: 'api' },
      { kind: 'foreman', repo: 'api', cli: 'claude', mode: 'yolo' },
      { kind: 'foreman', repo: 'api', cli: 'codex' },
      { kind: 'foreman', repo: 'api', cli: 'opencode' },
      { kind: 'foreman', repo: 'api', cli: 'antigravity' },
      { kind: 'lane-fast', repo: 'api', cli: 'codex', mode: 'yolo' },
      { kind: 'lane-research', repo: 'api', cli: 'opencode', mode: 'yolo', model: 'opencode:p/m' },
    ]);
  } finally {
    page.close();
  }
});

// Bug it catches (#3839): closing #modal-new left Mode set to YOLO so the next open silently reused YOLO.
test('closing #modal-new resets Mode to Auto', async () => {
  const targets = [{ kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [], targets, foremen: [] });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    const btnNew = doc.getElementById('btn-new');
    const cliSel = doc.getElementById('new-cli');
    const modeSel = doc.getElementById('new-mode');
    const pickYolo = () => {
      btnNew.click();
      cliSel.value = 'claude';
      cliSel.dispatchEvent(new w.Event('change'));
      modeSel.value = 'yolo';
      modeSel.dispatchEvent(new w.Event('change'));
      assert.equal(modeSel.value, 'yolo');
    };

    pickYolo();
    doc.getElementById('new-close').click();
    assert.equal(modeSel.value, 'auto');
    btnNew.click();
    cliSel.value = 'claude';
    cliSel.dispatchEvent(new w.Event('change'));
    assert.equal(modeSel.value, 'auto');
    doc.getElementById('new-cancel').click();

    pickYolo();
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(modeSel.value, 'auto');
    btnNew.click();
    cliSel.value = 'claude';
    cliSel.dispatchEvent(new w.Event('change'));
    assert.equal(modeSel.value, 'auto');
  } finally {
    page.close();
  }
});

// Bug it catches (#3842): Find bar hijacked plain Ctrl+F or non-macOS Cmd+F, fired outside the pane,
// missed case/regex/Enter/Shift+Enter/invalid-regex handling, or left decorations on Escape, tab switch, or History.
test('live Find bar scopes Ctrl+Shift+F, passes plain Ctrl+F through, handles toggles and invalid regex, and clears on close/switch', async () => {
  const sessions = [
    { id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' },
    { id: 's-2', kind: 'shell-local', repo: 'web', label: 'web shell' },
  ];
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    setup(w) {
      Object.defineProperty(w.navigator, 'platform', { configurable: true, value: 'Linux x86_64' });
    },
    fetchHandler(url, opts) {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-find', expiresIn: 15 });
      }
      if (url.startsWith('/api/terms/s-1/history')) {
        return jsonResp({ lines: ['line'], alternateOn: false });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    const findBar = doc.getElementById('find-bar');
    const findInput = doc.getElementById('find-input');
    const findStatus = doc.getElementById('find-status');
    const btnFind = doc.getElementById('btn-find');
    assert.equal(findInput.getAttribute('maxlength'), '500');

    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // Add a focusable element inside the mounted pane to simulate xterm's textarea.
    const termArea = doc.createElement('textarea');
    adapters[0].el.appendChild(termArea);
    termArea.focus();

    // Plain Ctrl+F and Linux Cmd+F must pass through untouched.
    const plainCtrlF = new w.KeyboardEvent('keydown', { key: 'f', ctrlKey: true, bubbles: true, cancelable: true });
    termArea.dispatchEvent(plainCtrlF);
    assert.equal(plainCtrlF.defaultPrevented, false);
    assert.equal(findBar.hidden, true);
    const linuxCmdF = new w.KeyboardEvent('keydown', { key: 'f', metaKey: true, bubbles: true, cancelable: true });
    termArea.dispatchEvent(linuxCmdF);
    assert.equal(linuxCmdF.defaultPrevented, false);
    assert.equal(findBar.hidden, true);

    // Ctrl+Shift+F outside #pane-host must not open the Find bar.
    const outsideBtn = doc.getElementById('btn-new');
    outsideBtn.focus();
    const outsideShortcut = new w.KeyboardEvent('keydown', { key: 'F', ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true });
    outsideBtn.dispatchEvent(outsideShortcut);
    assert.equal(outsideShortcut.defaultPrevented, false);
    assert.equal(findBar.hidden, true);

    // Ctrl+Shift+F inside the terminal pane opens and focuses the Find bar.
    termArea.focus();
    const openEv = new w.KeyboardEvent('keydown', { key: 'F', ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true });
    termArea.dispatchEvent(openEv);
    assert.equal(openEv.defaultPrevented, true);
    assert.equal(findBar.hidden, false);
    assert.equal(btnFind.getAttribute('aria-expanded'), 'true');
    assert.equal(doc.activeElement, findInput);

    // Typing searches incrementally; Enter searches forward; Shift+Enter and buttons search backward/forward.
    findInput.value = 'foo';
    findInput.dispatchEvent(new w.Event('input'));
    assert.deepEqual(adapters[0].findCalls.at(-1), {
      dir: 'next',
      query: 'foo',
      opts: { caseSensitive: false, regex: false, incremental: true },
    });
    assert.equal(findStatus.hidden, true);

    findInput.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true }));
    assert.deepEqual(adapters[0].findCalls.at(-1), {
      dir: 'next',
      query: 'foo',
      opts: { caseSensitive: false, regex: false },
    });
    findInput.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', shiftKey: true, bubbles: true, cancelable: true }));
    assert.deepEqual(adapters[0].findCalls.at(-1), {
      dir: 'prev',
      query: 'foo',
      opts: { caseSensitive: false, regex: false },
    });
    doc.getElementById('btn-find-prev').click();
    assert.equal(adapters[0].findCalls.at(-1).dir, 'prev');
    doc.getElementById('btn-find-next').click();
    assert.equal(adapters[0].findCalls.at(-1).dir, 'next');

    // Case and regex toggles re-run with updated options.
    doc.getElementById('btn-find-case').click();
    doc.getElementById('btn-find-regex').click();
    assert.deepEqual(adapters[0].findCalls.at(-1), {
      dir: 'next',
      query: 'foo',
      opts: { caseSensitive: true, regex: true, incremental: true },
    });

    // Invalid regex clears decorations and shows "Invalid regex" without calling findNext.
    const countBeforeBad = adapters[0].findCalls.length;
    const clearsBeforeBad = adapters[0].clearSearchCalls;
    findInput.value = '[bad';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(adapters[0].findCalls.length, countBeforeBad);
    assert.equal(adapters[0].clearSearchCalls, clearsBeforeBad + 1);
    assert.equal(findStatus.hidden, false);
    assert.equal(findStatus.textContent, 'Invalid regex');
    assert.ok(findStatus.classList.contains('err'));

    // No-match result shows "No matches" without error styling.
    adapters[0].findResult = false;
    findInput.value = 'nope';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(findStatus.hidden, false);
    assert.equal(findStatus.textContent, 'No matches');
    assert.equal(findStatus.classList.contains('err'), false);

    // Escape closes the bar, clears decorations, and restores focus to the terminal adapter.
    const clearsBeforeEsc = adapters[0].clearSearchCalls;
    const focusesBeforeEsc = adapters[0].focusCalls;
    findInput.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(findBar.hidden, true);
    assert.equal(btnFind.getAttribute('aria-expanded'), 'false');
    assert.equal(adapters[0].clearSearchCalls, clearsBeforeEsc + 1);
    assert.equal(adapters[0].focusCalls, focusesBeforeEsc + 1);

    // Clicking Find toggles open/closed; opening History closes Find and clears decorations.
    btnFind.click();
    assert.equal(findBar.hidden, false);
    const clearsBeforeHist = adapters[0].clearSearchCalls;
    doc.getElementById('btn-history').click();
    await settle();
    assert.equal(findBar.hidden, true);
    assert.equal(adapters[0].clearSearchCalls, clearsBeforeHist + 1);
    doc.getElementById('btn-history-close').click();

    // Switching tabs closes Find and clears decorations on the previous pane.
    btnFind.click();
    assert.equal(findBar.hidden, false);
    const clearsBeforeSwitch = adapters[0].clearSearchCalls;
    doc.querySelector('#srail-list .sitem[data-session-id="s-2"]').click();
    await settle();
    await settle();
    assert.equal(findBar.hidden, true);
    assert.equal(adapters[0].clearSearchCalls, clearsBeforeSwitch + 1);
  } finally {
    page.close();
  }
});

// Bug it catches (#3842): macOS Cmd+F failed to open the Find bar or stopped passing plain Ctrl+F through.
test('live Find bar binds Cmd+F on macOS while leaving plain Ctrl+F untouched', async () => {
  const sessions = [{ id: 's-mac', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    setup(w) {
      Object.defineProperty(w.navigator, 'platform', { configurable: true, value: 'MacIntel' });
    },
    fetchHandler(url, opts) {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-mac', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();
    sockets[0].open();
    const termArea = doc.createElement('textarea');
    adapters[0].el.appendChild(termArea);
    termArea.focus();

    const plainCtrlF = new w.KeyboardEvent('keydown', { key: 'f', ctrlKey: true, bubbles: true, cancelable: true });
    termArea.dispatchEvent(plainCtrlF);
    assert.equal(plainCtrlF.defaultPrevented, false);
    assert.equal(doc.getElementById('find-bar').hidden, true);

    const cmdF = new w.KeyboardEvent('keydown', { key: 'f', metaKey: true, bubbles: true, cancelable: true });
    termArea.dispatchEvent(cmdF);
    assert.equal(cmdF.defaultPrevented, true);
    assert.equal(doc.getElementById('find-bar').hidden, false);
    assert.equal(doc.activeElement, doc.getElementById('find-input'));
  } finally {
    page.close();
  }
});

// Bug it catches (#3846): terminal-chrome.js failed to render progress states 1..4 on .gtab and .sitem,
// rebuilt DOM nodes instead of updating in place, or failed to clear bars on state 0, disconnect, and exit.
test('terminal chrome renders OSC 9;4 progress states 1..4, updates in place, and clears on 0/disconnect/exit', async () => {
  const sessions = [{ id: 's-prog', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: 'tok-prog' });
    }
    if (url.startsWith('/api/terms/s-prog/history') && method === 'GET') {
      return jsonResp({ lines: [] });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { doc, adapters, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-prog"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    await settle();

    const tab = doc.querySelector('#tab-list .gtab[data-session-id="s-prog"]');
    const rail = doc.querySelector('#srail-list .sitem[data-session-id="s-prog"]');
    assert.equal(tab.querySelector('.term-progress'), null);
    assert.equal(rail.querySelector('.term-progress'), null);

    const checkBars = (cls, state, pct) => {
      for (const el of [tab, rail]) {
        const bar = el.querySelector(':scope > .term-progress');
        assert.ok(bar, `expected progress bar for ${cls}`);
        assert.ok(bar.classList.contains(cls), `expected class ${cls}, got ${bar.className}`);
        assert.equal(bar.dataset.progressState, String(state));
        assert.equal(bar.getAttribute('aria-hidden'), 'true');
        const fill = bar.querySelector('.term-progress-fill');
        assert.equal(fill.dataset.progressValue, String(pct));
        assert.equal(fill.style.transform, `scaleX(${pct / 100})`);
      }
    };

    // States 1..4 receive normalized values from ct-term.js (clamping lives in ct-term.js).
    adapters[0].emitProgress({ state: 1, value: 42 });
    checkBars('is-normal', 1, 42);
    const tabBarRef = tab.querySelector(':scope > .term-progress');
    const railBarRef = rail.querySelector(':scope > .term-progress');

    adapters[0].emitProgress({ state: 1, value: 100 });
    checkBars('is-normal', 1, 100);
    assert.equal(tab.querySelector(':scope > .term-progress'), tabBarRef, 'tab bar updates in place');
    assert.equal(rail.querySelector(':scope > .term-progress'), railBarRef, 'rail bar updates in place');

    adapters[0].emitProgress({ state: 2, value: 0 });
    checkBars('is-error', 2, 0);
    adapters[0].emitProgress({ state: 3, value: 15 });
    checkBars('is-indeterminate', 3, 100);
    adapters[0].emitProgress({ state: 4, value: 65 });
    checkBars('is-paused', 4, 65);

    // State 0 clears bars from both .gtab and .sitem.
    adapters[0].emitProgress({ state: 0, value: 0 });
    assert.equal(tab.querySelector('.term-progress'), null);
    assert.equal(rail.querySelector('.term-progress'), null);

    // Bug it catches (F1): server WebSocket close left the stale progress bar visible during "Reconnecting…"
    // when the ws close handler did not clear entry.progress (unlike Disconnect, which clears it in closeEntryWs).
    adapters[0].emitProgress({ state: 1, value: 55 });
    assert.ok(doc.querySelector('#tab-list .gtab .term-progress'));
    sockets[0].close(1000, 'session detached');
    await settle();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Reconnecting…');
    assert.equal(doc.querySelector('#tab-list .gtab .term-progress'), null);
    assert.equal(doc.querySelector('#srail-list .sitem .term-progress'), null);

    // Reconnect and verify session exit message clears progress bar.
    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    sockets[1].open();
    await settle();
    adapters[0].emitProgress({ state: 4, value: 30 });
    assert.ok(doc.querySelector('#tab-list .gtab .term-progress'));
    sockets[1].receive(JSON.stringify({ type: 'exited', exitStatus: 0 }));
    await settle();
    assert.equal(doc.querySelector('#tab-list .gtab .term-progress'), null);
    assert.equal(doc.querySelector('#srail-list .sitem .term-progress'), null);
  } finally {
    page.close();
  }
});

// jsdom cannot run CSS animations. All four activity markers must respect reduced motion.
// Bug it catches: a selector regrouping broke a strict regex, or a later unconditional rule
// (such as .chat-pending-ring or .chat-step.is-now > .chat-step-sum svg) overrode an earlier
// prefers-reduced-motion: reduce reset; walk CSSOM rules in cascade order so overrides fail.
test('reduced motion stops working spin and waiting pulse', () => {
  const dom = new JSDOM('');
  try {
    const style = dom.window.document.createElement('style');
    style.textContent = read('terminal.css');
    dom.window.document.head.append(style);
    const reducedAnimation = (selector) => {
      let name = '';
      const apply = (rule) => {
        if (rule.type === 1 && rule.selectorText?.split(',').some((s) => s.trim() === selector) && rule.style.animationName) {
          name = rule.style.animationName;
        }
      };
      for (const rule of style.sheet.cssRules) {
        if (rule.type === 1) apply(rule);
        else if (rule.type === 4 && rule.conditionText.replace(/\s+/g, ' ').trim() === '(prefers-reduced-motion: reduce)') {
          for (const inner of rule.cssRules) apply(inner);
        }
      }
      return name;
    };
    for (const selector of ['.dot-working', '.dot-waiting', '.chat-pending-ring', '.chat-step.is-now > .chat-step-sum svg']) {
      assert.equal(reducedAnimation(selector), 'none', `${selector} must stop animating under prefers-reduced-motion: reduce`);
    }
  } finally {
    dom.window.close();
  }
});

const boardKey = 'conveyor-board-layout-2';

async function alertsPage(layout, parent) {
  const sessions = [{ id: 'a', agentState: 'working' }, { id: 'b', agentState: 'working' }];
  const full = makeLastSessionFetch(() => structuredClone(sessions));
  let alerts;
  const page = await bootTerminalPage({
    setup(w) {
      captureActivityTimer(w);
      if (parent) {
        Object.defineProperty(w, 'self', { configurable: true, value: {} });
        Object.defineProperty(w, 'parent', { configurable: true, value: parent });
      }
      if (layout) w.localStorage.setItem(boardKey, JSON.stringify(layout));
      alerts = installNotifyStub(w, layout?.notify.enabled ? 'granted' : 'default');
      w.focus = () => {};
    },
    fetchHandler: (url, opts) => url === '/api/terms?state=1' ? jsonResp({ sessions }) : full(url, opts),
  });
  const button = page.doc.querySelector('.tbar-right #btn-alerts');
  const read = () => JSON.parse(page.w.localStorage.getItem(boardKey));
  return { ...page, alerts, sessions, button, read };
}

test('Alerts opts into terminal alone, requests permission and opens one tagged background wait', async () => {
  const { close, button, w, read, sessions, alerts, doc, sockets } = await alertsPage();
  try {
    assert.equal(button.hidden, false);
    doc.querySelector('.sitem-sel').click();
    await settle();
    assert.equal(doc.querySelector('.gtab.active').dataset.sessionId, 'a');
    button.click();
    assert.equal(alerts.requested(), 1);
    assert.equal(read().notify.enabled, true);
    assert.deepEqual(read().notify.events, { terminal: true, needs: false, suite: false, idle: false });
    Object.assign(sessions[1], { agentState: 'waiting', agentUpdatedAt: '2026-12-01T12:00:00Z' });
    await w.activityTimer.fn();
    await w.activityTimer.fn();
    assert.equal(alerts.created.length, 1);
    assert.equal(alerts.created[0].opts.tag, 'conveyor-term-waiting:b:2026-12-01T12:00:00Z');
    // Opening and reconnecting in the background must not rearm the same wait.
    doc.hasFocus = () => false;
    alerts.created[0].onclick();
    await settle();
    assert.equal(doc.querySelector('.gtab.active').dataset.sessionId, 'b');
    const socket = sockets.at(-1);
    socket.open();
    socket.close(1000, 'session detached');
    await settle();
    doc.getElementById('btn-reconnect').click();
    await settle();
    assert.notEqual(sockets.at(-1), socket);
    sockets.at(-1).open();
    assert.equal(alerts.created.length, 1);
    // A network drop fires error before close and must not rearm the same background wait.
    const dropped = sockets.at(-1);
    dropped.dispatchEvent(new Event('error'));
    dropped.close(1006, 'connection failed');
    await settle();
    assert.equal(alerts.created.length, 1);
  } finally { close(); }
});

test('Alerts restores terminal-only opt-in on reload and tracks other tabs without overwriting Board choices', async () => {
  const events = { terminal: true, needs: false, suite: false, idle: false };
  const first = await alertsPage({ notify: { enabled: false, events: { needs: true, suite: true, idle: true } } });
  let saved;
  try {
    first.button.click();
    saved = first.read();
  } finally { first.close(); }
  const { close, button, w, read } = await alertsPage(saved);
  try {
    assert.equal(button.getAttribute('aria-pressed'), 'true');
    assert.equal(read().notify.enabled, true);
    assert.deepEqual(read().notify.events, events);
    const layout = { theme: 'dark', notify: { enabled: true, sound: true, events: { ...events, terminal: false, idle: true } } };
    w.localStorage.setItem(boardKey, JSON.stringify(layout));
    w.dispatchEvent(new w.StorageEvent('storage', { key: boardKey, newValue: JSON.stringify(layout) }));
    assert.equal(button.getAttribute('aria-pressed'), 'false');
    button.click();
    layout.notify.events.terminal = true;
    assert.deepEqual(read(), layout);
    button.click();
    layout.notify.events.terminal = false;
    assert.deepEqual(read(), layout);
  } finally { close(); }
});

test('Alerts in /terminal updates open Board preferences and both pages tag the same wait alike', async () => {
  const { v2 } = await import('./dashboard-view.ct2-helpers.mjs');
  const { close, button, w, sessions, alerts } = await alertsPage();
  const board = v2({ tab: 'overview' });
  try {
    const desktop = installNotifyStub(board, 'granted');
    await settle();
    board.termsReply = jsonResp({ mode: 'local', unlocked: true, sessions: structuredClone(sessions) });
    board.dispatchEvent(new board.Event('focus'));
    await settle();
    board.document.getElementById('customize-open').click();
    button.click();
    const newValue = w.localStorage.getItem(boardKey);
    board.localStorage.setItem(boardKey, newValue);
    board.dispatchEvent(new board.StorageEvent('storage', { key: boardKey, newValue }));
    assert.equal(board.document.getElementById('notify-terminal').checked, true);
    Object.assign(sessions[1], { agentState: 'waiting', agentUpdatedAt: '2026-12-01T12:00:00Z' });
    await w.activityTimer.fn();
    board.termsReply = jsonResp({ mode: 'local', unlocked: true, sessions });
    board.dispatchEvent(new board.Event('focus'));
    await settle();
    assert.equal(desktop.created.length, 1);
    assert.equal(alerts.created.length, 1);
    assert.ok(alerts.created[0].opts.tag);
    assert.equal(desktop.created[0].opts.tag, alerts.created[0].opts.tag);
    board.document.getElementById('notify-terminal').click();
    assert.equal(JSON.parse(board.localStorage.getItem(boardKey)).notify.events.terminal, false);
  } finally {
    board.close();
    close();
  }
});

test('embedded terminal sends waiting and attached state only to its origin without duplicate alerts', async () => {
  const messages = [];
  const parent = { postMessage: (message, origin) => messages.push({ message, origin }) };
  const { close, button, w, alerts, doc, sockets, sessions } = await alertsPage(
    { notify: { enabled: true, events: { terminal: true } } }, parent);
  try {
    assert.equal(button.hidden, false);
    assert.equal(button.getAttribute('aria-pressed'), 'true');
    assert.equal(button.classList.contains('on'), true);
    doc.querySelector('.sitem-sel').click();
    await settle();
    sockets[0].open();
    sessions[1].agentState = 'waiting';
    await w.activityTimer.fn();
    assert.deepEqual(JSON.parse(JSON.stringify(messages.at(-1))), {
      origin: w.location.origin,
      message: { type: 'conveyor-term-agent-state', activeSessionId: 'a', waitingCount: 1, waitingSessions: [sessions[1]], attached: [sessions[0]] },
    });
    // A socket close detaches the pane without telling the Board the wait ended.
    doc.querySelector('.sitem[data-session-id="b"] .sitem-sel').click();
    await settle();
    sockets[1].open();
    // The attached row replaces the polled row in Board alerts and must carry the wait reason.
    sessions[1].agentDetail = 'permission';
    await w.activityTimer.fn();
    assert.equal(messages.at(-1).message.attached.find(row => row.id === 'b').agentDetail, 'permission');
    sockets[1].close(1000, 'session detached');
    assert.equal(messages.at(-1).message.waitingCount, 1);
    assert.equal(messages.at(-1).message.attached.some(row => row.id === 'b'), false);
    // The error render before close(1006) must not tell the Board that the wait ended.
    doc.getElementById('btn-reconnect').click();
    await settle();
    const dropped = sockets.at(-1);
    assert.notEqual(dropped, sockets[1]);
    dropped.open();
    dropped.dispatchEvent(new Event('error'));
    assert.equal(messages.at(-1).message.waitingCount, 1);
    dropped.close(1006, 'connection failed');
    assert.equal(messages.at(-1).message.waitingCount, 1);
    assert.equal(alerts.created.length, 0);
    assert.equal(doc.title.includes('waiting'), false);
  } finally { close(); }
});

// Bug it catches: initAlerts returned early when embedded, hiding More > Alerts inside the Board, dropping permission requests, or firing duplicate alerts.
test('embedded Alerts toggles Board preference both ways, requests permission, and sends one alert from the Board', async () => {
  const { v2 } = await import('./dashboard-view.ct2-helpers.mjs');
  const board = v2({ tab: 'overview' });
  const { close, button, w, read, sessions, alerts } = await alertsPage(undefined, { postMessage() {} });
  try {
    const desktop = installNotifyStub(board, 'granted');
    await settle();
    board.termsReply = jsonResp({ mode: 'local', unlocked: true, sessions: structuredClone(sessions) });
    board.dispatchEvent(new board.Event('focus'));
    await settle();
    board.document.getElementById('customize-open').click();
    assert.equal(button.hidden, false);
    assert.equal(button.getAttribute('aria-pressed'), 'false');
    assert.equal(button.classList.contains('on'), false);
    assert.equal(board.document.getElementById('notify-terminal').checked, false);

    // Turning Alerts on saves the shared setting, requests permission synchronously, and updates Preferences.
    button.click();
    assert.equal(alerts.requested(), 1);
    assert.equal(button.getAttribute('aria-pressed'), 'true');
    assert.equal(button.classList.contains('on'), true);
    assert.equal(read().notify.enabled, true);
    assert.deepEqual(read().notify.events, { terminal: true, needs: false, suite: false, idle: false });
    const onValue = w.localStorage.getItem(boardKey);
    board.localStorage.setItem(boardKey, onValue);
    board.dispatchEvent(new board.StorageEvent('storage', { key: boardKey, newValue: onValue }));
    assert.equal(board.document.getElementById('notify-terminal').checked, true);

    // A waiting agent produces one alert from the Board and none from the embedded terminal.
    Object.assign(sessions[1], { agentState: 'waiting', agentUpdatedAt: '2026-12-01T12:00:00Z' });
    await w.activityTimer.fn();
    board.termsReply = jsonResp({ mode: 'local', unlocked: true, sessions });
    board.dispatchEvent(new board.Event('focus'));
    await settle();
    assert.equal(alerts.created.length, 0);
    assert.equal(desktop.created.length, 1);

    // Turning Alerts off via Preferences updates the embedded button on storage sync.
    board.document.getElementById('notify-terminal').click();
    const offValue = board.localStorage.getItem(boardKey);
    w.localStorage.setItem(boardKey, offValue);
    w.dispatchEvent(new w.StorageEvent('storage', { key: boardKey, newValue: offValue }));
    assert.equal(button.getAttribute('aria-pressed'), 'false');
    assert.equal(button.classList.contains('on'), false);

    // Clicking Alerts on then clicking again turns Agent waiting or finished on then off.
    button.click();
    assert.equal(read().notify.events.terminal, true);
    assert.equal(button.getAttribute('aria-pressed'), 'true');
    button.click();
    assert.equal(read().notify.events.terminal, false);
    assert.equal(button.getAttribute('aria-pressed'), 'false');
  } finally {
    board.close();
    close();
  }
});

// Bug it catches: missing or blocked browser Notification reverts Alerts or omits the in-Board fallback notice.
test('embedded Alerts stays on and shows fallback notices when Notification is missing or blocked', async () => {
  const { close, button, w, read, doc } = await alertsPage(undefined, { postMessage() {} });
  try {
    delete w.Notification;
    button.click();
    await settle();
    assert.equal(button.getAttribute('aria-pressed'), 'true');
    assert.equal(read().notify.enabled, true);
    assert.equal(read().notify.events.terminal, true);
    assert.equal(doc.getElementById('term-notice').hidden, false);
    assert.equal(doc.getElementById('term-notice-text').textContent,
      'This browser shows alerts only while the Board is open.');

    doc.getElementById('btn-notice-dismiss').click();
    assert.equal(doc.getElementById('term-notice').hidden, true);
    button.click();
    const preDenied = installNotifyStub(w, 'denied');
    button.click();
    await settle();
    assert.equal(preDenied.requested(), 0);
    assert.equal(button.getAttribute('aria-pressed'), 'true');
    assert.equal(read().notify.events.terminal, true);
    assert.equal(doc.getElementById('term-notice').hidden, false);
    assert.equal(doc.getElementById('term-notice-text').textContent,
      'Notifications are blocked in this browser. Alerts show inside the Board.');

    doc.getElementById('btn-notice-dismiss').click();
    assert.equal(doc.getElementById('term-notice').hidden, true);
    button.click();
    const promptDenied = installNotifyStub(w, 'default', (ctor) => {
      ctor.permission = 'denied';
      return Promise.resolve('denied');
    });
    button.click();
    await settle();
    assert.equal(promptDenied.requested(), 1);
    assert.equal(button.getAttribute('aria-pressed'), 'true');
    assert.equal(read().notify.events.terminal, true);
    assert.equal(doc.getElementById('term-notice').hidden, false);
    assert.equal(doc.getElementById('term-notice-text').textContent,
      'Notifications are blocked in this browser. Alerts show inside the Board.');
  } finally { close(); }
});

// Bug it catches (#4577): Terminal More > Alerts skips push subscription/removal or fails without naming the step.
test('Terminal Alerts subscribes with pushManager, unsubscribes when turned off, and names failed steps', async () => {
  const { close, button, w, doc } = await alertsPage(undefined, { postMessage() {} });
  try {
    const calls = [];
    let sub = null;
    const endpoint = 'https://web.push.apple.com/term-sub-1';
    const pubKey = 'BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U';
    let failSave = false;
    w.pushManager = {
      getSubscription: async () => sub,
      subscribe: async () => {
        calls.push('subscribe');
        sub = {
          endpoint,
          toJSON: () => ({ endpoint, keys: { p256dh: pubKey, auth: 'AAAAAAAAAAAAAAAAAAAAAA' } }),
          unsubscribe: async () => { calls.push('unsubscribe'); sub = null; return true; },
        };
        return sub;
      },
    };
    const origFetch = w.fetch;
    w.fetch = async (url, init) => {
      const u = String(url);
      if (u.startsWith('/api/push/')) {
        calls.push(u);
        if (u === '/api/push/key') return { ok: true, status: 200, text: async () => JSON.stringify({ publicKey: pubKey }) };
        if (u === '/api/push/subscribe' && failSave) return { ok: false, status: 500, text: async () => 'disk full' };
        return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true }) };
      }
      return origFetch(url, init);
    };
    const alerts = installNotifyStub(w, 'default');
    button.click();
    await settle();
    assert.equal(alerts.requested(), 1);
    assert.ok(calls.includes('subscribe'));
    assert.ok(calls.includes('/api/push/subscribe'));

    button.click();
    await settle();
    assert.ok(calls.includes('unsubscribe'));
    assert.ok(calls.includes('/api/push/unsubscribe'));

    failSave = true;
    button.click();
    await settle();
    assert.match(doc.getElementById('term-notice-text').textContent, /Could not save push subscription on the Board/i);
  } finally { close(); }
});

// Bug it catches (#4577, E2): terminal-status.js wrote localStorage before pushManager.subscribe() or sub.unsubscribe()
// finished, so the parent Board listening on storage hydrated the stale subscription state.
test('Terminal Alerts defers localStorage write until pushManager subscribe and unsubscribe finish', async () => {
  const { close, button, w } = await alertsPage(undefined, { postMessage() {} });
  try {
    let sub = null;
    let resolveSub;
    let resolveUnsub;
    const endpoint = 'https://web.push.apple.com/term-race-1';
    const pubKey = 'BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U';
    w.pushManager = {
      getSubscription: async () => sub,
      subscribe: () => new Promise((resolve) => {
        resolveSub = () => {
          sub = {
            endpoint,
            toJSON: () => ({ endpoint, keys: { p256dh: pubKey, auth: 'AAAAAAAAAAAAAAAAAAAAAA' } }),
            unsubscribe: () => new Promise((res) => {
              resolveUnsub = () => { sub = null; res(true); };
            }),
          };
          resolve(sub);
        };
      }),
    };
    const origFetch = w.fetch;
    w.fetch = async (url, init) => {
      const u = String(url);
      if (u.startsWith('/api/push/')) {
        if (u === '/api/push/key') return { ok: true, status: 200, text: async () => JSON.stringify({ publicKey: pubKey }) };
        return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true }) };
      }
      return origFetch(url, init);
    };
    installNotifyStub(w, 'granted');
    const readTerminal = () => {
      const notify = JSON.parse(w.localStorage.getItem('conveyor-board-layout-2') || '{}').notify;
      return Boolean(notify?.enabled && notify?.events?.terminal);
    };

    button.click();
    await settle();
    assert.equal(readTerminal(), false, 'localStorage must not enable terminal alerts before subscribe resolves');

    resolveSub();
    await settle();
    assert.equal(readTerminal(), true);

    button.click();
    await settle();
    assert.equal(readTerminal(), true, 'localStorage must not disable terminal alerts before unsubscribe resolves');

    resolveUnsub();
    await settle();
    assert.equal(readTerminal(), false);
  } finally { close(); }
});

// Bug it catches (F1, F2, F3, F4): terminal-status.js drifting onto a local push helper copy, changing Terminal
// key-read wording, or adding page-hide viewing listeners when embedded.
test('Terminal delegates push helpers to CT_PUSH, keeps its own key-read wording, and skips page-hide reports when embedded', async () => {
  const pubKey = 'BEl62iUYgUivxIkv69yViEuiBIa-Ib9-SkvMeAtA3LFgDzkrxZJjSgSnfckjBJuBkr3qBUYIHBQFLXYp5Nksh8U';
  const sub = {
    endpoint: 'https://push.example/term-shared',
    toJSON: () => ({ endpoint: 'https://push.example/term-shared', keys: { p256dh: pubKey, auth: 'AAAAAAAAAAAAAAAAAAAAAA' } }),
    unsubscribe: async () => true,
  };
  let keyFail = true;
  let saveFail = true;
  const { close, button, w, doc } = await alertsPage(undefined);
  try {
    w.pushManager = { getSubscription: async () => null, subscribe: async () => sub };
    const origFetch = w.fetch;
    w.fetch = async (url, init) => {
      const u = String(url);
      if (u === '/api/push/key') {
        return keyFail
          ? { ok: false, status: 503, text: async () => 'key unavailable' }
          : { ok: true, status: 200, text: async () => JSON.stringify({ publicKey: pubKey }) };
      }
      if (u === '/api/push/subscribe' && saveFail) {
        return { ok: false, status: 500, text: async () => 'save exploded' };
      }
      if (u.startsWith('/api/push/')) return { ok: true, status: 200, text: async () => JSON.stringify({ ok: true }) };
      return origFetch(url, init);
    };
    const seen = { loadPushKey: 0, post: [], replyReason: 0, reportViewing: [] };
    for (const name of ['loadPushKey', 'post', 'replyReason', 'reportViewing']) {
      const orig = w.CT_PUSH[name];
      w.CT_PUSH[name] = (...args) => {
        if (name === 'post') seen.post.push(args[0]);
        else if (name === 'reportViewing') seen.reportViewing.push([args[1], Boolean(args[2])]);
        else seen[name] += 1;
        return orig(...args);
      };
    }
    installNotifyStub(w, 'granted');
    button.click();
    await settle();
    assert.ok(seen.loadPushKey >= 1, 'Terminal must load push key via CT_PUSH.loadPushKey');
    assert.equal(doc.getElementById('term-notice-text').textContent, 'Could not read push key from the Board. key unavailable');

    keyFail = false;
    button.click();
    await settle();
    button.click();
    await settle();
    assert.ok(seen.post.includes('/api/push/subscribe'), 'Terminal must POST subscribe via CT_PUSH.post');
    assert.ok(seen.replyReason >= 1, 'Terminal must format error reason via CT_PUSH.replyReason');
    assert.match(doc.getElementById('term-notice-text').textContent, /save exploded/);

    saveFail = false;
    button.click();
    await settle();
    button.click();
    await settle();
    doc.hasFocus = () => true;
    doc.querySelector('.sitem-sel').click();
    await settle();
    assert.ok(seen.reportViewing.length >= 1, 'Terminal must report viewed session via CT_PUSH.reportViewing');
  } finally { close(); }

  // Embedded Terminal with pushManager present at boot must not register visibilitychange or pagehide viewing reports.
  const embeddedReports = [];
  const full = makeLastSessionFetch(() => [{ id: 'a', agentState: 'working' }]);
  const emb = await bootTerminalPage({
    setup(win) {
      captureActivityTimer(win);
      Object.defineProperty(win, 'self', { configurable: true, value: {} });
      Object.defineProperty(win, 'parent', { configurable: true, value: { postMessage() {} } });
      win.pushManager = { getSubscription: async () => sub, subscribe: async () => sub };
      installNotifyStub(win, 'granted');
      win.focus = () => {};
    },
    fetchHandler(url, init) {
      if (String(url) === '/api/push/key') return Promise.resolve({ ok: true, status: 200, text: async () => JSON.stringify({ publicKey: pubKey }) });
      if (String(url).startsWith('/api/push/')) return Promise.resolve({ ok: true, status: 200, text: async () => '{}' });
      return full(url, init);
    },
  });
  try {
    emb.w.CT_PUSH.reportViewing(sub, 'a');
    assert.equal(emb.w.CT_PUSH.hasViewing(), true);
    const orig = emb.w.CT_PUSH.reportViewing;
    emb.w.CT_PUSH.reportViewing = (...args) => { embeddedReports.push(args); return orig(...args); };
    Object.defineProperty(emb.doc, 'hidden', { configurable: true, value: true });
    emb.doc.dispatchEvent(new emb.w.Event('visibilitychange'));
    emb.w.dispatchEvent(new emb.w.Event('pagehide'));
    assert.deepEqual(embeddedReports, [], 'embedded Terminal must not add page-hide/visibilitychange viewing reports');
  } finally { emb.close(); }
});

async function clearPage(sessions, send, width = 1280) {
  const chat = makeChatRouter({ sessions });
  let locked = false;
  const page = await bootTerminalPage({
    width,
    setup: captureActivityTimer,
    fetchHandler(url, opts) {
      if (url.endsWith('/chat/send')) return send();
      if (url === '/api/terms' || url.startsWith('/api/terms?state=1')) {
        return jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: !locked,
          sessions: locked ? [] : sessions.map(s => ({ ...s })), targets: [] });
      }
      return chat(url, opts);
    },
  });
  const get = id => page.doc.getElementById(id);
  const select = async id => {
    page.doc.querySelector(`.sitem[data-session-id="${id}"] .sitem-sel`).click();
    await settle();
  };
  const sends = () => page.calls.filter(c => c.url.endsWith('/chat/send')).map(({ url, opts }) =>
    [opts.method, url, JSON.parse(opts.body)]);
  const poll = page.w.activityTimer.fn;
  return { ...page, get, select, sends, poll, lock: () => { locked = true; return poll(); } };
}

test('Clear context keeps the tab row in both modes and sends only the confirmed CLI command', async () => {
  const sessions = ['claude', 'codex', 'opencode', 'antigravity', 'shell'].map(cli =>
    ({ id: cli, cli, label: 'Research', repo: 'web', chatSupported: cli !== 'shell' }));
  const pending = Promise.withResolvers();
  const page = await clearPage(sessions, () => pending.promise);
  try {
    const { doc, w, get, select, sends } = page;
    const row = get('btn-session-clear');
    const more = get('btn-more-clear');
    const modal = get('modal-clear');
    assert.equal(more.previousElementSibling.id, 'btn-more-handoff');
    assert.equal(more.nextElementSibling.id, 'btn-more-reset');
    await select('shell');
    assert.ok(row.hidden && more.disabled);
    assert.ok(doc.querySelector('[data-touch-key="Clear"]').disabled);
    for (const [cli, label] of [['opencode', 'OpenCode'], ['antigravity', 'Antigravity'], ['claude', 'Claude Code']]) {
      await select(cli);
      get('view-toggle').querySelector('[data-view-mode="terminal"]').click();
      assert.equal(row.parentElement, get('session-row'));
      assert.equal(row.previousElementSibling, get('tab-list'));
      assert.ok(!row.hidden && !row.parentElement.hidden);
      row.focus();
      row.click();
      assert.equal(doc.activeElement, get('clear-cancel'));
      assert.equal(get('clear-command').textContent, '/clear');
      assert.equal(get('clear-target').textContent, `Research (${label})`);
      get('clear-cancel').click();
      assert.equal(doc.activeElement, row);
    }
    get('view-toggle').querySelector('[data-view-mode="chat"]').click();
    await settle();
    assert.ok(doc.querySelector('.pane.is-chat-open'));
    assert.ok(!row.hidden && !row.parentElement.hidden);
    more.closest('details').open = true;
    more.click();
    assert.equal(more.closest('details').open, false);
    assert.equal(doc.activeElement, get('clear-cancel'));
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    assert.ok(modal.hidden);
    assert.deepEqual(sends(), []);
    row.click();
    sessions[0].agentState = 'working';
    await page.poll();
    assert.ok(row.disabled && more.disabled && doc.querySelector('[data-touch-key="Clear"]').disabled);
    get('clear-confirm').click();
    assert.match(get('clear-error').textContent, /busy/);
    assert.deepEqual(sends(), []);
    sessions[0].agentState = 'idle';
    await page.poll();
    get('clear-confirm').click();
    get('clear-confirm').click();
    await settle();
    assert.deepEqual(sends(), [['POST', '/api/terms/claude/chat/send', { text: '/clear', attachments: [] }]]);
    assert.match(doc.querySelector('.chat-ububble-command').textContent, /\/clear/);
    pending.resolve(jsonResp({ submitted: true }));
    await settle();
    assert.ok(modal.hidden);
    get('btn-split').click();
    await settle();
    doc.querySelector('.pane[data-session-id="codex"] .pane-act-menu').click();
    sessions[1].agentState = 'working';
    await page.poll();
    assert.ok(get('pane-menu-clear').disabled);
    sessions[1].agentState = 'idle';
    await page.poll();
    get('pane-menu-clear').click();
    assert.ok(get('pane-menu').hidden);
    assert.equal(doc.activeElement, get('clear-cancel'));
    assert.equal(get('clear-command').textContent, '/new');
    get('clear-confirm').click();
    await settle();
    assert.deepEqual(sends()[1], ['POST', '/api/terms/codex/chat/send', { text: '/new', attachments: [] }]);
    assert.ok(modal.hidden);
  } finally { page.close(); }
});

test('phone Terminal Clear context keeps refusals inline and blocks a session that exits during confirmation', async () => {
  const sessions = [{ id: 'term', cli: 'codex', label: 'Shell' }];
  const page = await clearPage(sessions, () => jsonResp('No foreground CLI', 409), 390);
  try {
    const { doc, get, select, sockets, sends } = page;
    await select('term');
    sockets[0].open();
    const clear = doc.querySelector('#touch-more-sheet [data-touch-key="Clear"]');
    doc.querySelector('#touch-bar [data-touch-key="More"]').click();
    assert.equal(get('touch-more-sheet').hidden, false);
    clear.click();
    assert.ok(get('touch-more-sheet').hidden);
    assert.equal(doc.activeElement, get('clear-cancel'));
    get('clear-confirm').click();
    await settle();
    assert.deepEqual(sends(), [['POST', '/api/terms/term/chat/send', { text: '/new', attachments: [] }]]);
    assert.equal(get('modal-clear').hidden, false);
    assert.equal(get('clear-error').textContent, 'No foreground CLI');
    sessions[0].dead = true;
    await page.poll();
    assert.ok(clear.disabled && get('btn-session-clear').disabled && get('btn-more-clear').disabled);
    get('clear-confirm').click();
    assert.equal(sends().length, 1);
    get('modal-clear').click();
    assert.ok(get('modal-clear').hidden);
  } finally { page.close(); }
});

test('Clear context read errors distinguish a command still in the box from an unconfirmed Enter', async () => {
  const sessions = [
    { id: 'term', cli: 'codex', label: 'Terminal' },
    { id: 'chat', cli: 'claude', label: 'Chat', chatSupported: true },
  ];
  const replies = [
    { submitted: false, reason: 'still-in-box', boxId: 'box' },
    { submitted: true, confirmed: false },
  ];
  const page = await clearPage(sessions, () => jsonResp({
    ...replies.shift(), cancelled: false, checkError: 'SSH read timed out',
  }));
  try {
    const { get, select } = page;
    for (const [id, status] of [['term', /still in the CLI input box/], ['chat', /sent Enter but could not confirm/]]) {
      await select(id);
      if (id === 'chat') {
        get('view-toggle').querySelector('[data-view-mode="chat"]').click();
        await settle();
        assert.ok(page.doc.querySelector('.pane.is-chat-open'));
      }
      get('btn-session-clear').click();
      get('clear-confirm').click();
      await settle();
      assert.equal(get('modal-clear').hidden, false);
      assert.ok(get('clear-confirm').disabled);
      assert.match(get('clear-error').textContent, status);
      assert.match(get('clear-error').textContent, /SSH read timed out/);
      get('clear-cancel').click();
    }
  } finally { page.close(); }
});

test('late Clear context replies cannot close another tab’s dialog or show an error after lock', async () => {
  const first = Promise.withResolvers();
  const second = Promise.withResolvers();
  const sessions = [{ id: 'one', cli: 'claude' }, { id: 'two', cli: 'codex' }];
  const replies = [first, second];
  const page = await clearPage(sessions, () => replies.shift().promise);
  try {
    const { get, select, sends } = page;
    await select('one');
    get('btn-session-clear').click();
    get('clear-confirm').click();
    get('clear-cancel').click();
    assert.ok(get('btn-session-clear').disabled);
    await select('two');
    get('btn-session-clear').click();
    first.resolve(jsonResp({ submitted: true }));
    await settle();
    assert.equal(get('modal-clear').hidden, false);
    assert.equal(get('clear-command').textContent, '/new');
    get('clear-confirm').click();
    assert.equal(sends().length, 2);
    await page.lock();
    second.resolve(jsonResp('Late refusal', 409));
    await settle();
    assert.ok(get('modal-clear').hidden && get('clear-error').hidden);
    assert.ok(get('btn-session-clear').disabled && get('btn-more-clear').disabled);
    assert.ok(page.doc.querySelector('[data-touch-key="Clear"]').disabled);
  } finally { page.close(); }
});

function captureActivityTimer(w) {
  w.setInterval = (fn, ms) => {
    w.activityTimer = { fn, ms };
    return 1;
  };
  w.clearInterval = id => { if (id === 1) w.activityTimer = null; };
}

test('activity poll picks up another page’s order even when membership is unchanged', async () => {
  const sessions = [{ id: 'a' }, { id: 'b' }];
  const full = makeLastSessionFetch(() => [...sessions]);
  const page = await bootTerminalPage({
    setup: captureActivityTimer,
    fetchHandler: (url, opts) => url === '/api/terms?state=1' ? jsonResp({ sessions }) : full(url, opts),
  });
  try {
    sessions.reverse();
    await page.w.activityTimer.fn();
    assert.equal(page.doc.querySelector('.sitem').dataset.sessionId, 'b');
    assert.equal(page.doc.querySelector('.gtab').dataset.sessionId, 'b');
  } finally { page.close(); }
});

test('a poll that finds terminals disabled stops polling without cancelling the admin policy button', async () => {
  const full = makeLastSessionFetch(() => []);
  const me = Promise.withResolvers();
  const page = await bootTerminalPage({
    setup: captureActivityTimer,
    fetchHandler(url, opts) {
      if (url === '/api/terms?state=1') return jsonResp({ mode: 'off', enrolled: false, unlocked: false });
      if (url === '/me') return me.promise;
      return full(url, opts);
    },
  });
  try {
    const { w, doc } = page;
    const pending = w.activityTimer.fn();
    await settle();
    assert.equal(w.activityTimer, null);
    assert.equal(doc.getElementById('empty-text').textContent, 'Checking account permissions…');
    me.resolve(jsonResp({ role: 'admin' }));
    await pending;
    assert.equal(doc.getElementById('btn-empty-policy').hidden, false);
  } finally { page.close(); }
});

test('a slow host does not reload the rail or drop focus while local activity changes', async () => {
  const local = { id: 'local', agentState: 'working' };
  const remote = { id: 'host-busy', agentState: 'working', host: 'buildbox' };
  let sessions = [local, remote];
  const full = makeLastSessionFetch(() => sessions);
  let reply = { sessions: [{ id: local.id, agentState: 'waiting' }], hostError: 'Host timed out' };
  const page = await bootTerminalPage({
    setup: captureActivityTimer,
    fetchHandler: (url, opts) => url === '/api/terms?state=1' ? jsonResp(reply) : full(url, opts),
  });
  try {
    const { w, doc, calls } = page;
    const button = doc.querySelector('[data-session-id="host-busy"] .sitem-sel');
    button.focus();
    await w.activityTimer.fn();
    assert.equal(calls.filter(c => c.url === '/api/terms').length, 1);
    assert.equal(doc.activeElement, button);
    assert.ok(button.querySelector('.dot-working'));
    assert.ok(doc.querySelector('.sitem.is-waiting[data-session-id="local"]'));
    assert.match(doc.getElementById('term-notice-text').textContent, /Host timed out/);
    // A complete list with the same omission really does mean the session ended.
    sessions = reply.sessions;
    reply = { sessions };
    await w.activityTimer.fn();
    assert.equal(button.isConnected, false);
    assert.equal(doc.querySelector('[data-session-id="host-busy"]'), null);
    assert.equal(calls.filter(c => c.url === '/api/terms').length, 2);
  } finally { page.close(); }
});

test('5 s activity polls preserve rail focus, update all markers and ignore replies after pagehide', async () => {
  const session = { id: 'a', cli: 'claude', agentState: 'working' };
  let sessions = [session];
  const full = makeLastSessionFetch(() => sessions);
  let reply = jsonResp({ sessions: [{ ...session }] });
  const page = await bootTerminalPage({
    setup: captureActivityTimer,
    fetchHandler: (url, opts) => url === '/api/terms?state=1' ? reply : full(url, opts),
  });
  try {
    const { w, doc, sockets, calls } = page;
    doc.querySelector('.sitem-sel').click();
    await settle();
    sockets[0].open();
    const button = doc.querySelector('.sitem-sel');
    const dot = button.querySelector('.dot-working');
    button.focus();
    assert.equal(w.activityTimer.ms, 5000);
    const tick = w.activityTimer.fn;
    Object.defineProperty(doc, 'hidden', { configurable: true, value: true });
    const beforeHidden = calls.length;
    await tick();
    assert.equal(calls.length, beforeHidden, 'hidden terminal must pause periodic activity reads');
    Object.defineProperty(doc, 'hidden', { configurable: true, value: false });
    await tick();
    assert.equal(doc.querySelector('.sitem-sel'), button);
    assert.equal(doc.activeElement, button);
    assert.equal(button.querySelector('.dot-working'), dot);
    assert.equal(button.querySelector('.sitem-sub').textContent, 'Claude Code · Working');

    const late = Promise.withResolvers();
    reply = late.promise;
    const pending = tick();
    await tick();
    assert.equal(calls.filter(c => c.url === '/api/terms?state=1').length, 2);
    late.resolve(jsonResp({ sessions: [{ id: 'a', agentState: 'waiting', agentDetail: 'approve' }] }));
    await pending;
    assert.equal(doc.activeElement, button);
    assert.equal(button.querySelector('.sitem-sub').textContent, 'Claude Code · Waiting for input');
    for (const selector of ['.sitem.is-waiting', '.gtab.is-waiting', '.pane-head']) {
      assert.equal(doc.querySelector(selector + ' .dot-waiting').title, 'Waiting for input: approve');
    }
    assert.equal(doc.title, '(1 waiting) Terminals · Conveyor');
    reply = jsonResp({ sessions: [{ id: 'a' }] });
    await tick();
    assert.equal(doc.title, 'Terminals · Conveyor');
    assert.equal(doc.querySelector('.is-waiting'), null);
    assert.equal(doc.querySelector('.sitem').title, '');

    sessions = [session, { id: 'b', label: 'new shell' }];
    reply = jsonResp({ sessions });
    await tick();
    assert.equal(calls.filter(c => c.url === '/api/terms').length, 2);
    assert.equal(doc.querySelectorAll('.sitem').length, 2);
    const last = Promise.withResolvers();
    reply = last.promise;
    const unloading = tick();
    w.dispatchEvent(new w.Event('pagehide'));
    last.resolve(jsonResp({ sessions: [{ id: 'a' }, { id: 'b', agentState: 'waiting' }] }));
    await unloading;
    assert.equal(w.activityTimer, null);
    assert.equal(doc.title, 'Terminals · Conveyor');
    assert.equal(doc.querySelector('.dot-waiting'), null);
  } finally { page.close(); }
});

test('older reads cannot prune a new terminal, revive an ended one or undo a lock', async () => {
  const first = { id: 'first', label: 'first shell' };
  const created = { id: 'new', repo: 'api', label: 'new shell' };
  const capability = { mode: 'admin-mfa', enrolled: true, unlocked: true, targets: [{ kind: 'shell-local', repo: 'api' }] };
  const full = makeLastSessionFetch(() => [first], [], () => jsonResp({}));
  let read;
  const poll = Promise.withResolvers();
  const page = await bootTerminalPage({
    setup: captureActivityTimer,
    fetchHandler(url, opts) {
      if (url === '/api/terms?state=1') return poll.promise;
      if (url === '/api/terms/lock') return jsonResp({});
      if (url === '/api/terms' && opts.method === 'POST') return jsonResp(created);
      if (url === '/api/terms') return read ? read.promise : jsonResp({ ...capability, sessions: [first] });
      return full(url, opts);
    },
  });
  try {
    const { doc, w, sockets } = page;
    let now = 0;
    w.performance.now = () => now;
    function startRead() {
      now += 1000; // Each stale read needs a distinct return, outside the duplicate event window.
      read = Promise.withResolvers();
      w.dispatchEvent(new w.Event('focus'));
    }
    async function answer(sessions) {
      read.resolve(jsonResp({ ...capability, sessions }));
      await settle();
    }
    doc.querySelector('.sitem-sel').click();
    await settle();
    sockets[0].open();
    // Both the focus refresh and the closed socket read the list before creation.
    startRead();
    sockets[0].close(1006);
    assert.equal(page.calls.filter(c => c.url === '/api/terms').length, 3);
    doc.getElementById('btn-new').click();
    doc.getElementById('new-project').value = 'api';
    doc.getElementById('new-project').dispatchEvent(new w.Event('change'));
    findButton(doc, 'Start terminal').click();
    await settle();
    await answer([first]);
    assert.ok(doc.querySelector('.gtab.active[data-session-id="new"]'));
    sockets[1].open();
    startRead();
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    await settle();
    await answer([first, created]);
    assert.equal(doc.querySelector('.sitem[data-session-id="new"]'), null);

    const pending = w.activityTimer.fn();
    startRead();
    assert.equal(doc.getElementById('btn-lock-toggle').disabled, false);
    doc.getElementById('btn-lock-toggle').click();
    await settle();
    await answer([first]);
    poll.resolve(jsonResp({ sessions: [{ id: 'first', agentState: 'waiting' }] }));
    await pending;
    assert.equal(w.activityTimer, null);
    assert.equal(doc.querySelector('.sitem'), null);
    assert.equal(doc.getElementById('empty-title').textContent, 'Terminals locked');
    assert.equal(doc.title, 'Terminals · Conveyor');
  } finally { page.close(); }
});

test('a failed activity read reports the error without dropping sessions, and an expired grant stops polling', async () => {
  const full = makeLastSessionFetch(() => [{ id: 'a', agentState: 'waiting' }]);
  let reply = jsonResp('tmux unavailable', 503);
  const page = await bootTerminalPage({
    setup: captureActivityTimer,
    fetchHandler: (url, opts) => url === '/api/terms?state=1' ? reply : full(url, opts),
  });
  try {
    const { w, doc } = page;
    await w.activityTimer.fn();
    assert.match(doc.getElementById('term-notice-text').textContent, /tmux unavailable/);
    assert.ok(doc.querySelector('.sitem.is-waiting'));
    reply = jsonResp({ mode: 'admin-mfa', enrolled: true, unlocked: false });
    await w.activityTimer.fn();
    assert.equal(doc.getElementById('term-notice').hidden, true);
    assert.equal(doc.querySelector('.sitem'), null);
    assert.equal(w.activityTimer, null);
    assert.equal(doc.title, 'Terminals · Conveyor');
  } finally { page.close(); }
});

test('server agent indicators survive rail activation and split without exposing detail as HTML', async () => {
  const detail = '<img src=x onerror=1> approve';
  const sessions = [
    { id: 'a', cli: 'claude', label: 'conveyor-belt foreman (claude)', agentState: 'idle' },
    { id: 'b', cli: 'antigravity', label: 'research', agentState: 'working' },
    { id: 'c', cli: 'claude', label: 'app foreman', agentState: 'waiting', agentDetail: detail },
    { id: 'd', cli: 'claude', label: 'second foreman', agentState: 'waiting' },
  ];
  const page = await bootTerminalPage({ width: 1280, fetchHandler: makeLastSessionFetch(() => sessions) });
  try {
    const { doc, sockets } = page;
    const style = doc.createElement('style');
    style.textContent = read('terminal.css');
    doc.head.append(style);
    const get = (surface, id) => doc.querySelector(`.${surface}[data-session-id="${id}"]`);
    const railStyle = id => doc.defaultView.getComputedStyle(get('sitem', id));
    const check = (id, state, subtitle, open) => {
      const row = get('sitem', id);
      const tab = get('gtab', id);
      assert.equal(row.querySelector('.sitem-sub').textContent, subtitle);
      assert.ok(row.querySelector('.sitem-state.is-' + state));
      assert.ok(row.querySelector('.sitem-close'));
      for (const el of [row, tab]) {
        assert.ok(el.querySelector('.dot-' + state));
        assert.equal(el.classList.contains('is-waiting'), state === 'waiting');
        if (state === 'waiting') assert.equal(el.title, 'Waiting for input: ' + detail);
      }
      if (open) {
        const head = get('pane', id).querySelector('.pane-head');
        assert.ok(head.querySelector('.dot-' + state));
        assert.ok(head.textContent.includes(subtitle));
      }
      assert.equal(doc.querySelector('.sitem img, .gtab img, .pane-head img'), null);
    };
    assert.equal(sockets.length, 0);
    check('a', 'idle', 'Claude Code · Idle', false);
    check('b', 'working', 'Antigravity · Working', false);
    check('c', 'waiting', 'Claude Code · Waiting for input', false);
    const foreman = get('sitem', 'a').querySelector('.sitem-sel');
    assert.equal(foreman.querySelector('.sitem-top').textContent, 'conveyor-belt foreman');
    assert.equal(get('gtab', 'a').querySelector('.gtab-sel').textContent, 'conveyor-belt foreman (claude)');
    foreman.click();
    await settle();
    sockets[0].open();
    assert.equal(get('gtab', 'a').querySelector('.gtab-sel').getAttribute('aria-selected'), 'true');
    const accent = railStyle('a').borderTopColor;
    doc.getElementById('btn-split').click();
    await settle();
    sockets[1].open();
    assert.ok(doc.querySelector('.shell-app.split-mode'));
    check('a', 'idle', 'Claude Code · Idle', true);
    assert.equal(get('pane', 'a').querySelector('.pane-head strong').textContent, 'conveyor-belt foreman');
    check('b', 'working', 'Antigravity · Working', true);
    get('sitem', 'c').querySelector('.sitem-sel').click();
    await settle();
    sockets[2].open();
    check('c', 'waiting', 'Claude Code · Waiting for input', true);
    // Waiting must not erase the selection border when two sessions need input.
    assert.equal(railStyle('c').borderTopColor, accent);
    assert.notEqual(railStyle('d').borderTopColor, accent);
    assert.equal(railStyle('c').borderLeftColor, railStyle('d').borderLeftColor);
  } finally {
    page.close();
  }
});

// A stale OSC report must not override a fault or return on reconnect.
test('OSC 7501 renders literal details and clears on close, disconnect, error and exit', async () => {
  const sessions = [{ id: 's-ps', kind: 'shell-local', repo: 'api', label: 'api shell', agentState: 'idle' }];
  let ticketSeq = 0;
  const page = await bootPage('https://localhost:8443/terminal?session=s-ps', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      ticketSeq += 1;
      return jsonResp({ ticket: `tok-ps-${ticketSeq}` });
    }
    if (url.startsWith('/api/terms/s-ps/history') && method === 'GET') {
      return jsonResp({ lines: ['done'] });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { doc, sockets, adapters } = page;
    const surfaces = () => ['.gtab', '.sitem', '.pane-head'].map((sel) => doc.querySelector(sel));
    const assertNoProgramStatus = (fault) => {
      for (const el of surfaces()) {
        assert.equal(el.querySelector('.dot').className, fault ? 'dot dot-' + fault : 'dot dot-ok dot-idle');
        assert.equal(el.querySelector('.sitem-state')?.textContent, fault || el.matches('.gtab') ? undefined : 'Idle');
        assert.equal(el.matches('.is-waiting'), false);
      }
      const [t, i] = surfaces();
      return { t, i };
    };
    const ws = sockets[0];
    const adapter = adapters[0];
    ws.open();
    await settle();

    // Emitting working status with HTML-like label renders literal text with no injected elements.
    const xssLabel = '<img src=x onerror=1> running task';
    adapter.emitProgramStatus({ state: 'working', progress: 42, label: xssLabel });
    const assertLive = (classes, word, tip) => {
      for (const el of surfaces()) {
        const dot = el.querySelector('.dot');
        assert.equal(dot.className, 'dot ' + classes);
        assert.equal(dot.title, tip);
        assert.equal(dot.getAttribute('aria-label'), tip);
        if (!el.matches('.gtab')) assert.equal(el.querySelector('.sitem-state').textContent, word);
        assert.equal(el.querySelector('img'), null);
      }
      assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
    };
    assertLive('dot-info dot-working', 'Working 42%', 'Working 42%: ' + xssLabel);
    adapter.emitProgramStatus({ state: 'blocked', kind: 'permission', label: xssLabel });
    assertLive('dot-warn dot-waiting', 'Waiting for input', 'Waiting for input (permission): ' + xssLabel);
    adapter.emitProgramStatus({ state: 'blocked', kind: 'permission' });
    assertLive('dot-warn dot-waiting', 'Waiting for input', 'Waiting for input (permission)');

    // WebSocket close clears entry.programStatus (checked after reconnect before any new status arrives).
    ws.close(1000, 'session detached');
    await settle();
    await settle();
    assertNoProgramStatus('warn');
    assert.equal(doc.getElementById('sbar-state').textContent, 'Reconnecting…');

    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    const ws2 = sockets[1];
    ws2.open();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
    const afterClose = assertNoProgramStatus();
    assert.ok(afterClose.t.querySelector('.dot').classList.contains('dot-ok'));
    assert.ok(afterClose.i.querySelector('.dot').classList.contains('dot-ok'));

    // Disconnect via End modal clears entry.programStatus (closeEntryWs suppresses the ws close handler).
    adapter.emitProgramStatus({ state: 'working', progress: 60, label: 'before disconnect' });
    assertLive('dot-info dot-working', 'Working 60%', 'Working 60%: before disconnect');
    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-disconnect').click();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Disconnected');
    assertNoProgramStatus('muted');

    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    const ws3 = sockets[2];
    ws3.open();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
    const afterDisc = assertNoProgramStatus();
    assert.ok(afterDisc.t.querySelector('.dot').classList.contains('dot-ok'));
    assert.ok(afterDisc.i.querySelector('.dot').classList.contains('dot-ok'));

    // WebSocket error (setEntryError) clears entry.programStatus (Retry calls closeEntryWs, suppressing close handler).
    adapter.emitProgramStatus({ state: 'working', progress: 70, label: 'before error' });
    assertLive('dot-info dot-working', 'Working 70%', 'Working 70%: before error');
    ws3.dispatchEvent(new Event('error'));
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Error');
    assertNoProgramStatus('bad');

    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    const ws4 = sockets[3];
    ws4.open();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
    const afterErr = assertNoProgramStatus();
    assert.ok(afterErr.t.querySelector('.dot').classList.contains('dot-ok'));
    assert.ok(afterErr.i.querySelector('.dot').classList.contains('dot-ok'));

    // Status emitted while disconnected is ignored by setProgramStatus and must not reappear on reconnect.
    doc.getElementById('btn-sbar-disconnect').click();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Disconnected');
    assertNoProgramStatus('muted');
    adapter.emitProgramStatus({ state: 'working', label: 'stale' });
    assertNoProgramStatus('muted');

    doc.getElementById('btn-reconnect').click();
    await settle();
    await settle();
    const ws5 = sockets[4];
    ws5.open();
    await settle();
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connected');
    const afterStale = assertNoProgramStatus();
    assert.ok(afterStale.t.querySelector('.dot').classList.contains('dot-ok'));
    assert.ok(afterStale.i.querySelector('.dot').classList.contains('dot-ok'));

    // Session exit clears program status display and keeps exited authoritative.
    adapter.emitProgramStatus({ state: 'working', label: 'building' });
    assertLive('dot-info dot-working', 'Working', 'Working: building');
    ws5.receive(JSON.stringify({ type: 'exited', exitStatus: 0 }));
    await settle();
    assertNoProgramStatus('muted');
    assert.equal(doc.getElementById('sbar-state').textContent, 'Exited (0)');
  } finally {
    page.close();
  }
});

// Bug it catches (#3894): terminal.js/terminal-ui.js/terminal-paste.js mishandled Ctrl+V, macOS Ctrl+V,
// Ctrl+Shift+V, Cmd+V, Find bar paste, modal input paste, or blocked terminal paste.
test('Ctrl+V and Ctrl+Shift+V route through DASH_TERM_PASTE with platform, Find bar, modal, and blocked guards', async () => {
  const sessions = [{ id: 's-kbd', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const savedPath = '/tmp/conveyor-term-images/s-kbd/20261221T100000Z-1.png';
  const pngBlob = new Blob([new Uint8Array([137, 80, 78, 71])], { type: 'image/png' });
  let clipMode = 'text';
  let clipReads = 0;
  let readTextCalls = 0;
  let platform = 'Linux x86_64';
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal',
    clipboard: {
      read: async () => {
        clipReads += 1;
        return clipMode === 'image'
          ? [{ types: ['image/png'], getType: async () => pngBlob }]
          : [{ types: ['text/plain'], getType: async () => new Blob(['pasted from clipboard'], { type: 'text/plain' }) }];
      },
      readText: async () => {
        readTextCalls += 1;
        throw new Error('readText must not be called when read exists');
      },
    },
    setup: (w) => {
      Object.defineProperty(w.navigator, 'platform', { configurable: true, get: () => platform });
    },
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && opts.method === 'POST') {
        return jsonResp({ ticket: 'tok-kbd', sessionId: 's-kbd', expiresIn: 15 });
      }
      if (url === '/api/terms/s-kbd/image' && opts.method === 'POST') {
        return jsonResp({ path: savedPath });
      }
      if (url === '/api/terms/s-kbd/history?lines=2000') {
        return jsonResp({ lines: [], alternateOn: false });
      }
      throw new Error(`unexpected fetch: ${opts.method || 'GET'} ${url}`);
    },
  });
  try {
    const { doc, calls, sockets, adapters, w } = page;
    doc.querySelector('#srail-list .sitem').click();
    await settle();
    await settle();
    sockets[0].open();
    const adapter = adapters[0];
    assert.equal(typeof adapter.onPasteShortcut, 'function');

    const makeKey = (target, props) => {
      const ev = new w.KeyboardEvent('keydown', { key: 'v', bubbles: true, cancelable: true, ...props });
      Object.defineProperty(ev, 'target', { value: target });
      const ret = adapter.onPasteShortcut(ev);
      return { ret, prevented: ev.defaultPrevented };
    };
    const paneTarget = doc.getElementById('pane-host');

    // Non-Mac Ctrl+V returns false without preventDefault and without reading clipboard or emitting 0x16.
    const sentBefore = sockets[0].sent.length;
    assert.deepEqual(makeKey(paneTarget, { ctrlKey: true }), { ret: false, prevented: false });
    assert.equal(clipReads, 0);
    assert.equal(sockets[0].sent.length, sentBefore);

    // Ctrl+Shift+V prevents default and pastes image via upload endpoint; reads text from the single read() when no image.
    clipMode = 'image';
    assert.deepEqual(makeKey(paneTarget, { ctrlKey: true, shiftKey: true, key: 'V' }), { ret: false, prevented: true });
    await settle();
    await settle();
    assert.equal(clipReads, 1);
    assert.equal(readTextCalls, 0);
    assert.equal(calls.filter((c) => c.url === '/api/terms/s-kbd/image').length, 1);
    assert.deepEqual(adapter.pasteCalls, [`${savedPath} `]);

    // macOS Ctrl+V prevents default and pastes clipboard text from read(); Cmd+V passes through untouched.
    platform = 'MacIntel';
    clipMode = 'text';
    assert.deepEqual(makeKey(paneTarget, { ctrlKey: true }), { ret: false, prevented: true });
    await settle();
    await settle();
    assert.equal(clipReads, 2);
    assert.equal(readTextCalls, 0);
    assert.deepEqual(adapter.pasteCalls, [`${savedPath} `, 'pasted from clipboard']);
    assert.deepEqual(makeKey(paneTarget, { metaKey: true }), { ret: true, prevented: false });
    assert.equal(clipReads, 2);

    // Composing keydown passes through.
    assert.deepEqual(makeKey(paneTarget, { ctrlKey: true, isComposing: true }), { ret: true, prevented: false });

    // Find bar input keeps normal browser paste for both shortcut and multiline/image paste event.
    doc.getElementById('btn-find').click();
    const findInput = doc.getElementById('find-input');
    assert.deepEqual(makeKey(findInput, { ctrlKey: true, shiftKey: true }), { ret: false, prevented: false });
    assert.equal(clipReads, 2);
    const findPaste = new w.Event('paste', { bubbles: true, cancelable: true });
    findPaste.clipboardData = {
      items: [{ type: 'image/png', getAsFile: () => pngBlob }],
      getData: () => 'line1\nline2',
    };
    findInput.dispatchEvent(findPaste);
    assert.equal(findPaste.defaultPrevented, false);
    assert.equal(calls.filter((c) => c.url === '/api/terms/s-kbd/image').length, 1);
    assert.equal(adapter.pasteCalls.length, 2);
    doc.getElementById('btn-find-close').click();

    // History open blocks terminal paste shortcuts with preventDefault; modal editable input keeps normal paste.
    doc.getElementById('btn-history').click();
    await settle();
    assert.deepEqual(makeKey(paneTarget, { ctrlKey: true }), { ret: false, prevented: true });
    assert.deepEqual(makeKey(paneTarget, { ctrlKey: true, shiftKey: true }), { ret: false, prevented: true });
    const modalInput = doc.createElement('input');
    doc.body.appendChild(modalInput);
    assert.deepEqual(makeKey(modalInput, { ctrlKey: true }), { ret: false, prevented: false });
    assert.equal(clipReads, 2);
  } finally {
    page.close();
  }
});

// Bug it catches: removeSession() did not reset touch keys when ending the active session, leaving Ctrl armed on the next tab
// if the End modal was dismissed while the kill request was in flight.
test('ending the active session disarms Ctrl on the touch bar for the next tab', async () => {
  const baseFetch = makeTouchBarFetch();
  let resolveKill = null;
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms/kill' && opts && opts.method === 'POST') {
        return new Promise((resolve) => { resolveKill = () => resolve(jsonResp({ ok: true })); });
      }
      return baseFetch(url, opts);
    },
  });
  try {
    const { doc, sockets } = page;
    const ctrlBtn = doc.querySelector('#touch-bar .touch-key[data-touch-key="Ctrl"]');
    doc.querySelector('#srail-list .sitem[data-session-id="s-k1"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    doc.querySelector('#srail-list .sitem[data-session-id="s-k2"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[1].open();

    doc.getElementById('btn-sbar-end').click();
    doc.getElementById('end-confirm').click();
    // Dismiss the End modal while the kill request is still in flight, then arm Ctrl on s-k2.
    doc.getElementById('end-cancel').click();
    ctrlBtn.click();
    assert.equal(ctrlBtn.getAttribute('aria-pressed'), 'true');
    assert.equal(ctrlBtn.classList.contains('on'), true);

    resolveKill();
    await settle();
    await settle();
    assert.ok(doc.querySelector('#srail-list .sitem[data-session-id="s-k1"].active'));
    assert.equal(ctrlBtn.disabled, false);
    assert.equal(ctrlBtn.getAttribute('aria-pressed'), 'false');
    assert.equal(ctrlBtn.classList.contains('on'), false);
  } finally {
    page.close();
  }
});

// Bug it catches (#4011 slice 2): New terminal left unconfigured Research lane projects disabled instead of showing
// Set up Research lane with defaults, streaming last line on Set up and start, retrying on error, or keeping
// no-checkout/invalid-pack/Fast lane states intact.
test('New terminal Research lane setup flow streams progress, retries on error, persists on reload, and guards exceptions', async () => {
  const models = {
    api: {
      claude: ['claude-opus-5-6', 'claude-fable-5-2'],
      codex: ['cx-1'],
      opencode: [],
      antigravity: [],
    },
  };
  const efforts = {
    claude: { 'claude-opus-5-6': ['low', 'medium'], 'claude-fable-5-2': ['low', 'medium', 'high'] },
    codex: { 'cx-1': ['medium', 'high'] },
  };
  let configured = false;
  let attempt = 0;
  const setupBodies = [];
  const startBodies = [];
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
    { kind: 'shell-host', repo: 'remote', label: 'remote shell' },
    { kind: 'shell-local', repo: 'badp', label: 'badp shell' },
  ];
  const ndjsonResp = (events) => ({
    ok: true,
    status: 200,
    headers: { get: () => 'application/x-ndjson' },
    text: async () => events.map((e) => JSON.stringify(e)).join('\n') + '\n',
  });
  const makeFetch = () => (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets,
        foremen: [],
        researchClis: configured ? { api: 'codex' } : {},
        researchModels: configured ? { api: 'cx-1' } : {},
        researchSetup: configured ? {
          remote: { status: 'no-checkout', error: 'remote has no main checkout on this machine.' },
          badp: { status: 'invalid-pack', error: 'lanes.research in .conveyor/project.json for badp is invalid.' },
        } : {
          api: {
            status: 'setup', folder: '/srv/api-research', registered: false,
            defaultCli: 'claude', defaultModel: 'claude-fable-5-2', defaultEffort: 'medium',
          },
          remote: { status: 'no-checkout', error: 'remote has no main checkout on this machine.' },
          badp: { status: 'invalid-pack', error: 'lanes.research in .conveyor/project.json for badp is invalid.' },
        },
        models,
        efforts,
      });
    }
    if (url === '/api/terms/research/setup' && method === 'POST') {
      attempt += 1;
      setupBodies.push(JSON.parse(opts.body));
      if (attempt === 1) {
        return ndjsonResp([
          { type: 'progress', line: 'conveyor: checking sandbox' },
          { type: 'progress', line: 'conveyor: sandbox unavailable' },
          { type: 'error', error: 'conveyor: sandbox unavailable' },
        ]);
      }
      configured = true;
      return ndjsonResp([
        { type: 'progress', line: 'conveyor: made the research lane worktree' },
        { type: 'done', repo: 'api', cli: 'codex', model: 'cx-1', effort: 'high' },
      ]);
    }
    if (url === '/api/terms' && method === 'POST') {
      const body = JSON.parse(opts.body);
      startBodies.push(body);
      return jsonResp({ id: 's-res-1', ...body, label: 'api research lane (codex)' }, 201);
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: 'tok-res-1' });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  };

  const page = await bootPage('https://localhost:8443/terminal', makeFetch());
  try {
    const { w, doc } = page;
    const change = (el, v) => { el.value = v; el.dispatchEvent(new w.Event('change')); };
    doc.getElementById('btn-new').click();
    change(doc.getElementById('new-session'), 'lane-research');

    // Defaults to Claude Code + defaults.research model/effort, explains folder + no commit.
    assert.equal(doc.getElementById('new-choice-title').textContent, 'Set up Research lane');
    assert.match(doc.getElementById('new-choice-desc').textContent, /\/srv\/api-research/);
    assert.match(doc.getElementById('new-choice-desc').textContent, /Commits nothing to api/);
    assert.equal(doc.getElementById('new-cli').disabled, false);
    assert.equal(doc.getElementById('new-cli').value, 'claude');
    assert.equal(doc.getElementById('new-model').value, 'claude-fable-5-2');
    assert.equal(doc.getElementById('new-effort').value, 'medium');
    assert.equal(doc.getElementById('new-submit').textContent, 'Set up and start');
    assert.equal(doc.getElementById('new-submit').disabled, false);

    // Exception states show no setup option and keep submit disabled; Fast lane stays unchanged.
    change(doc.getElementById('new-project'), 'remote');
    assert.equal(doc.getElementById('new-choice-title').textContent, 'Research lane · No local checkout');
    assert.equal(doc.getElementById('new-cli').disabled, true);
    assert.equal(doc.getElementById('new-submit').disabled, true);
    change(doc.getElementById('new-project'), 'badp');
    assert.equal(doc.getElementById('new-choice-title').textContent, 'Research lane · Invalid setting');
    assert.match(doc.getElementById('new-choice-desc').textContent, /\.conveyor\/project\.json/);
    assert.equal(doc.getElementById('new-submit').disabled, true);
    change(doc.getElementById('new-session'), 'lane-fast');
    assert.equal(doc.getElementById('new-submit').textContent, 'Start terminal');
    assert.equal(doc.getElementById('new-submit').disabled, false);

    // Back to api -> switch to Codex + cx-1 + high -> first submit fails with reason and Try again.
    change(doc.getElementById('new-session'), 'lane-research');
    change(doc.getElementById('new-project'), 'api');
    change(doc.getElementById('new-cli'), 'codex');
    change(doc.getElementById('new-effort'), 'high');
    doc.getElementById('new-submit').click();
    await settle();
    await settle();
    assert.equal(setupBodies.length, 1);
    assert.deepEqual(setupBodies[0], { repo: 'api', cli: 'codex', model: 'cx-1', effort: 'high' });
    assert.equal(startBodies.length, 0);
    assert.equal(doc.getElementById('new-error').textContent, 'conveyor: sandbox unavailable');
    assert.equal(doc.getElementById('new-cli-note').textContent, 'conveyor: sandbox unavailable');
    assert.equal(doc.getElementById('new-submit').textContent, 'Try again');
    assert.equal(doc.getElementById('new-submit').disabled, false);

    // Retry succeeds, refreshes capability, and starts the terminal with the chosen CLI/model/effort.
    doc.getElementById('new-submit').click();
    await settle();
    await settle();
    await settle();
    assert.equal(setupBodies.length, 2);
    assert.deepEqual(startBodies, [{ kind: 'lane-research', repo: 'api', cli: 'codex', model: 'cx-1', effort: 'high' }]);
  } finally {
    page.close();
  }

  // After a reload, GET /api/terms shows the lane as set up with the chosen CLI and model.
  const reloaded = await bootPage('https://localhost:8443/terminal', makeFetch());
  try {
    const { w, doc } = reloaded;
    doc.getElementById('btn-new').click();
    const s = doc.getElementById('new-session');
    s.value = 'lane-research';
    s.dispatchEvent(new w.Event('change'));
    assert.equal(doc.getElementById('new-choice-title').textContent, 'Research lane · Codex');
    assert.equal(doc.getElementById('new-cli').value, 'codex');
    assert.equal(doc.getElementById('new-model').value, 'cx-1');
    assert.equal(doc.getElementById('new-submit').textContent, 'Start terminal');
  } finally {
    reloaded.close();
  }
});

// Bug it catches (E1, E2, #4011 slice 2): Research lane setup kept a stale agent CLI from Foreman or another
// configured project instead of defaulting to Claude Code + default model/effort, and closing/reopening the dialog
// while setup ran made handleNewSubmit post kind 'foreman' from live state.newKind instead of 'lane-research'.
test('Research lane setup resets stale agent CLI to defaults and keeps submitted lane kind across cancel/reopen', async () => {
  const models = {
    api: { claude: ['claude-opus-5-6', 'claude-fable-5-2'], codex: ['cx-1'] },
    other: { claude: ['claude-opus-5-6'], codex: ['cx-other'] },
  };
  const efforts = {
    claude: { 'claude-opus-5-6': ['low'], 'claude-fable-5-2': ['low', 'medium', 'high'] },
    codex: { 'cx-1': ['medium'], 'cx-other': ['medium'] },
  };
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
    { kind: 'shell-local', repo: 'other', label: 'other shell' },
  ];
  let setupDone = false;
  let resolveSetup = null;
  const startBodies = [];
  const ndjsonResp = (events) => ({
    ok: true,
    status: 200,
    headers: { get: () => 'application/x-ndjson' },
    text: async () => events.map((e) => JSON.stringify(e)).join('\n') + '\n',
  });
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets,
        foremen: [],
        researchClis: setupDone ? { other: 'codex', api: 'claude' } : { other: 'codex' },
        researchModels: setupDone ? { other: 'cx-other', api: 'claude-fable-5-2' } : { other: 'cx-other' },
        researchSetup: setupDone ? {} : {
          api: {
            status: 'setup', folder: '/srv/api-research', registered: false,
            defaultCli: 'claude', defaultModel: 'claude-fable-5-2', defaultEffort: 'medium',
          },
        },
        models,
        efforts,
      });
    }
    if (url === '/api/terms/research/setup' && method === 'POST') {
      return new Promise((resolve) => {
        resolveSetup = () => {
          setupDone = true;
          resolve(ndjsonResp([
            { type: 'done', repo: 'api', cli: 'claude', model: 'claude-fable-5-2', effort: 'medium' },
          ]));
        };
      });
    }
    if (url === '/api/terms' && method === 'POST') {
      const body = JSON.parse(opts.body);
      startBodies.push(body);
      return jsonResp({ id: 's-res-2', ...body, label: 'api research lane (claude)' }, 201);
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: 'tok-res-2' });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    const change = (el, v) => { el.value = v; el.dispatchEvent(new w.Event('change')); };

    // Earlier Foreman CLI selection ('codex') must reset to Claude Code defaults on entering Research lane setup.
    doc.getElementById('btn-new').click();
    change(doc.getElementById('new-cli'), 'codex');
    change(doc.getElementById('new-session'), 'lane-research');
    assert.equal(doc.getElementById('new-cli').value, 'claude');
    assert.equal(doc.getElementById('new-model').value, 'claude-fable-5-2');
    assert.equal(doc.getElementById('new-effort').value, 'medium');

    // Switching from another configured Research lane project ('codex') to setup project resets to defaults too.
    change(doc.getElementById('new-project'), 'other');
    assert.equal(doc.getElementById('new-cli').value, 'codex');
    change(doc.getElementById('new-project'), 'api');
    assert.equal(doc.getElementById('new-cli').value, 'claude');
    assert.equal(doc.getElementById('new-model').value, 'claude-fable-5-2');
    assert.equal(doc.getElementById('new-effort').value, 'medium');

    // Closing and reopening New terminal while setup runs must still start lane-research, not foreman.
    doc.getElementById('new-submit').click();
    await settle();
    assert.equal(typeof resolveSetup, 'function');
    doc.getElementById('new-cancel').click();
    doc.getElementById('btn-new').click();
    assert.equal(doc.getElementById('new-session').value, 'foreman');
    resolveSetup();
    await settle();
    await settle();
    await settle();
    assert.deepEqual(startBodies, [{
      kind: 'lane-research', repo: 'api', cli: 'claude', model: 'claude-fable-5-2', effort: 'medium',
    }]);
  } finally {
    page.close();
  }
});

// Bug it catches (#4011 slice 3): New terminal treated a dirty registered Research lane folder as a plain error
// instead of showing branch name + changed file count with Use a new folder and Cancel, or sent newFolder on Cancel.
test('New terminal dirty Research lane folder shows branch and count, supports Cancel, and starts via Use a new folder', async () => {
  const models = {
    api: { claude: ['claude-fable-5-2'] },
    other: { claude: ['claude-fable-5-2'] },
  };
  const efforts = { claude: { 'claude-fable-5-2': ['low', 'medium'] } };
  const targets = [
    { kind: 'shell-local', repo: 'api', label: 'api shell' },
    { kind: 'shell-local', repo: 'other', label: 'other shell' },
  ];
  let setupDone = false;
  let failNewFolderOnce = true;
  const setupBodies = [];
  const startBodies = [];
  const ndjsonResp = (events) => ({
    ok: true,
    status: 200,
    headers: { get: () => 'application/x-ndjson' },
    text: async () => events.map((e) => JSON.stringify(e)).join('\n') + '\n',
  });
  const page = await bootPage('https://localhost:8443/terminal', (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({
        mode: 'local',
        enrolled: true,
        unlocked: true,
        sessions: [],
        targets,
        foremen: [],
        researchClis: setupDone ? { api: 'claude' } : {},
        researchModels: setupDone ? { api: 'claude-fable-5-2' } : {},
        researchSetup: setupDone ? {} : {
          api: {
            status: 'setup', folder: '/srv/custom-dirty', registered: true,
            defaultCli: 'claude', defaultModel: 'claude-fable-5-2', defaultEffort: 'medium',
          },
          other: {
            status: 'setup', folder: '/srv/other-research', registered: false,
            defaultCli: 'claude', defaultModel: 'claude-fable-5-2', defaultEffort: 'medium',
          },
        },
        models,
        efforts,
      });
    }
    if (url === '/api/terms/research/setup' && method === 'POST') {
      const body = JSON.parse(opts.body);
      setupBodies.push(body);
      if (!body.newFolder) {
        return ndjsonResp([
          { type: 'progress', line: "conveyor: the research lane's worktree /srv/custom-dirty is on wip-notes with 2 changed files; commit or drop them, or run create with --new-folder" },
          {
            type: 'dirty',
            folder: '/srv/custom-dirty',
            branch: 'wip-notes',
            changedFiles: 2,
            error: "conveyor: the research lane's worktree /srv/custom-dirty is on wip-notes with 2 changed files; commit or drop them, or run create with --new-folder",
          },
        ]);
      }
      if (failNewFolderOnce) {
        failNewFolderOnce = false;
        return ndjsonResp([
          { type: 'progress', line: 'conveyor: codex is not on PATH' },
          { type: 'error', error: 'conveyor: codex is not on PATH' },
        ]);
      }
      setupDone = true;
      return ndjsonResp([
        { type: 'progress', line: 'conveyor: made the research lane worktree' },
        { type: 'done', repo: 'api', cli: 'claude', model: 'claude-fable-5-2', effort: 'medium' },
      ]);
    }
    if (url === '/api/terms' && method === 'POST') {
      const body = JSON.parse(opts.body);
      startBodies.push(body);
      return jsonResp({ id: 's-res-nf', ...body, label: 'api research lane (claude)' }, 201);
    }
    if (url === '/api/terms/ticket' && method === 'POST') {
      return jsonResp({ ticket: 'tok-res-nf' });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  });
  try {
    const { w, doc } = page;
    const change = (el, v) => { el.value = v; el.dispatchEvent(new w.Event('change')); };
    const dirtyBox = doc.getElementById('new-research-dirty');
    const submitBtn = doc.getElementById('new-submit');
    const cancelBtn = doc.getElementById('new-cancel');

    // Trigger dirty response -> shows branch name and changed file count with Use a new folder and Cancel.
    doc.getElementById('btn-new').click();
    change(doc.getElementById('new-session'), 'lane-research');
    submitBtn.click();
    await settle();
    await settle();
    assert.equal(dirtyBox.hidden, false);
    assert.match(dirtyBox.textContent, /wip-notes/);
    assert.match(dirtyBox.textContent, /2 changed files/);
    assert.equal(doc.getElementById('new-error').hidden, true);
    assert.equal(submitBtn.textContent, 'Use a new folder');
    assert.equal(cancelBtn.textContent, 'Cancel');
    // Bug it catches (E2, #4011 slice 3; #4551 slice 3): summary contradicted Use a new folder, and #new-cli-note duplicated it as a third box.
    assert.doesNotMatch(doc.getElementById('new-choice-desc').textContent, /Uses \/srv\/custom-dirty/);
    assert.match(doc.getElementById('new-choice-desc').textContent, /Leaves \/srv\/custom-dirty untouched/);
    assert.equal(doc.getElementById('new-cli-note').hidden, true);
    assert.equal(doc.getElementById('new-cli-note').textContent, '');
    assert.equal(startBodies.length, 0);

    // Switching projects clears the dirty banner and resets submit text.
    change(doc.getElementById('new-project'), 'other');
    assert.equal(dirtyBox.hidden, true);
    assert.equal(submitBtn.textContent, 'Set up and start');

    // Trigger dirty again -> Cancel closes modal with no second setup call or terminal start.
    change(doc.getElementById('new-project'), 'api');
    submitBtn.click();
    await settle();
    await settle();
    assert.equal(dirtyBox.hidden, false);
    cancelBtn.click();
    assert.equal(doc.getElementById('modal-new').hidden, true);
    assert.equal(setupBodies.length, 2);
    assert.equal(startBodies.length, 0);

    // Reopen -> dirty banner is cleared; trigger dirty -> Use a new folder fails once -> Try again keeps newFolder:true.
    doc.getElementById('btn-new').click();
    change(doc.getElementById('new-session'), 'lane-research');
    assert.equal(dirtyBox.hidden, true);
    assert.equal(submitBtn.textContent, 'Set up and start');
    submitBtn.click();
    await settle();
    await settle();
    assert.equal(dirtyBox.hidden, false);
    assert.equal(submitBtn.textContent, 'Use a new folder');
    submitBtn.click();
    await settle();
    await settle();
    // Bug it catches (E1, #4011 slice 3): failed Use a new folder dropped newFolder so Try again lost the choice.
    assert.equal(doc.getElementById('new-error').textContent, 'conveyor: codex is not on PATH');
    assert.equal(submitBtn.textContent, 'Try again');
    assert.equal(dirtyBox.hidden, false);
    assert.match(dirtyBox.textContent, /Choose Try again/);
    assert.equal(startBodies.length, 0);
    submitBtn.click();
    await settle();
    await settle();
    await settle();
    assert.deepEqual(setupBodies.at(-2), {
      repo: 'api', cli: 'claude', model: 'claude-fable-5-2', effort: 'medium', newFolder: true,
    });
    assert.deepEqual(setupBodies.at(-1), {
      repo: 'api', cli: 'claude', model: 'claude-fable-5-2', effort: 'medium', newFolder: true,
    });
    assert.deepEqual(startBodies, [{
      kind: 'lane-research', repo: 'api', cli: 'claude', model: 'claude-fable-5-2', effort: 'medium',
    }]);
    assert.equal(dirtyBox.hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#4501, D1): initial and reconnecting non-passive sockets omitted or failed to clamp fitted
// pane dims, sent duplicate resizes after open, or attached dims to passive URLs.
test('initial and reconnecting WebSockets include clamped fitted cols/rows, reconcile once after open, and passive URLs omit dims', async () => {
  const sessions = [{ id: 's-size', kind: 'shell-local', repo: 'api', label: 'size' }];
  let nextDims = { cols: 640, rows: 250 };
  let ticketSeq = 0;
  let fakeTimers;
  const customTerm = {
    createTermAdapter() {
      return {
        renderer: 'dom',
        async mount() { return { cols: 80, rows: 24 }; },
        setInputMode() { return false; },
        blur() { return false; },
        setTheme() {},
        setFontSize() {},
        remeasureFont() { return true; },
        write(_b, done) { if (done) done(); return true; },
        onUserInput() { return () => {}; },
        onTermReply() { return () => {}; },
        onProgressChange() { return () => {}; },
        onProgramStatusChange() { return () => {}; },
        onBlur() { return () => {}; },
        fit() { return { ...nextDims }; },
        focusQuiet() {},
        dispose() {},
      };
    },
  };
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        ticketSeq += 1;
        return jsonResp({ ticket: `tok-size-${ticketSeq}` });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    termAdapter: customTerm,
    setup: (w) => { fakeTimers = installFakeTimers(w); },
  });
  try {
    const { w, doc, sockets } = page;
    assert.equal(
      w.DASH_TERM.wsUrlForSession('s-size', w.location, { passive: true, cols: 120, rows: 36 }),
      'wss://localhost:8443/ws/term/s-size?passive=1',
    );
    doc.querySelector('#srail-list .sitem[data-session-id="s-size"]').click();
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    assert.equal(sockets[0].url, 'wss://localhost:8443/ws/term/s-size?cols=500&rows=200');
    sockets[0].open();
    assert.deepEqual(sockets[0].sent.map((m) => JSON.parse(m)), [{ type: 'resize', cols: 500, rows: 200 }]);

    // Drop and reconnect after pane shrinks -> new URL carries fresh dims and reconciles once after open.
    nextDims = { cols: 100, rows: 40 };
    sockets[0].close(1006, 'drop');
    await settle();
    await settle();
    fakeTimers.flush(1000);
    await settle();
    await settle();
    assert.equal(sockets.length, 2);
    assert.equal(sockets[1].url, 'wss://localhost:8443/ws/term/s-size?cols=100&rows=40');
    sockets[1].open();
    assert.deepEqual(sockets[1].sent.map((m) => JSON.parse(m)), [{ type: 'resize', cols: 100, rows: 40 }]);
  } finally {
    page.close();
  }
});

// Bug it catches (#4501, D2): wake/online failed to ping connected sessions, pong failed to cancel the 2 s
// timeout, missing pong failed to reconnect, online left backoff timers sleeping, or disconnected keystrokes replayed.
test('visibilitychange and online send ping, pong cancels 2 s timeout, missing pong reconnects, online wakes backoff, and keystrokes are not replayed', async () => {
  const sessions = [{ id: 's-wake', kind: 'shell-local', repo: 'api', label: 'wake' }];
  let ticketSeq = 0;
  let fakeTimers;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        ticketSeq += 1;
        return jsonResp({ ticket: `tok-wake-${ticketSeq}` });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      fakeTimers = installFakeTimers(w);
      Object.defineProperty(w.document, 'visibilityState', { configurable: true, get: () => 'visible' });
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-wake"]').click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(sockets[0].sent.length, 1);

    // visibilitychange -> visible sends ping; pong cancels the 2 s timeout.
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    assert.deepEqual(JSON.parse(sockets[0].sent[1]), { type: 'ping' });
    sockets[0].receive('{"type":"pong"}');
    fakeTimers.flush(2000);
    assert.equal(sockets[0].readyState, 1);
    assert.equal(sockets.length, 1);

    // online sends ping; missing pong forces close and reconnect after 2 s with a fresh ticket.
    w.dispatchEvent(new w.Event('online'));
    assert.deepEqual(JSON.parse(sockets[0].sent[2]), { type: 'ping' });
    const probeTimer = fakeTimers.timers.find((t) => !t.cleared && !t.ran && t.ms === 2000);
    assert.ok(probeTimer, 'expected 2 s wake probe timer');
    fakeTimers.flush(2000);
    await settle();
    await settle();
    assert.equal(sockets[0].readyState, 3);
    assert.equal(sockets.length, 2);
    assert.deepEqual([...sockets[1].protocols], ['conveyor-term-v1', 'conveyor-ticket-tok-wake-2']);
    sockets[1].open();

    // Drop socket into backoff, type unconfirmed input, then online wakes reconnect immediately without replay.
    sockets[1].close(1006, 'drop');
    await settle();
    await settle();
    adapters[0].emitInput('do-not-replay\r');
    const pendingBackoff = fakeTimers.timers.find((t) => !t.cleared && !t.ran && t.ms === 1000);
    assert.ok(pendingBackoff, 'expected pending 1 s backoff timer');
    w.dispatchEvent(new w.Event('online'));
    assert.equal(pendingBackoff.cleared, true);
    await settle();
    await settle();
    assert.equal(sockets.length, 3);
    assert.deepEqual([...sockets[2].protocols], ['conveyor-term-v1', 'conveyor-ticket-tok-wake-3']);
    sockets[2].open();
    assert.deepEqual(sockets[2].sent.map((m) => JSON.parse(m)), [{ type: 'resize', cols: 120, rows: 36 }]);
  } finally {
    page.close();
  }
});

// Bug it catches (#4501, D2): close code 1012 waited the full 1 s backoff on first retry instead of ~250 ms
// jitter, or stopped using exponential backoff on the second retry.
test('close code 1012 retries after ~250 ms jitter and uses exponential backoff on subsequent retries', async () => {
  const sessions = [{ id: 's-1012', kind: 'shell-local', repo: 'api', label: 'restart' }];
  let ticketSeq = 0;
  let fakeTimers;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        ticketSeq += 1;
        if (ticketSeq === 2) return jsonResp('unavailable', 503);
        return jsonResp({ ticket: `tok-1012-${ticketSeq}` });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      fakeTimers = installFakeTimers(w);
      w.Math.random = () => 0.75;
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-1012"]').click();
    await settle();
    await settle();
    sockets[0].open();
    sockets[0].close(1012, 'service restart');
    await settle();
    await settle();

    const firstRetry = fakeTimers.timers.find((t) => !t.cleared && !t.ran);
    assert.ok(firstRetry, 'expected first 1012 retry timer');
    assert.equal(firstRetry.ms, 275);
    assert.ok(firstRetry.ms >= 200 && firstRetry.ms <= 300);

    // 2nd attempt hits 503 -> falls back to existing exponential backoff (2000 ms for attempt 2).
    fakeTimers.flush(firstRetry.ms);
    await settle();
    await settle();
    const secondRetry = fakeTimers.timers.find((t) => !t.cleared && !t.ran);
    assert.ok(secondRetry, 'expected second exponential backoff timer');
    assert.equal(secondRetry.ms, 2000);
    fakeTimers.flush(2000);
    await settle();
    await settle();
    assert.equal(sockets.length, 2);
    assert.deepEqual([...sockets[1].protocols], ['conveyor-term-v1', 'conveyor-ticket-tok-1012-3']);
  } finally {
    page.close();
  }
});

// Bug it catches (#4501, D2): transient initial ticket failures (network error, 502) stopped at error
// instead of entering normal backoff, or 1008 allowed online to reconnect with a stale grant.
test('initial ticket network error and 502 enter backoff while 1008 refuses reconnect even on online', async () => {
  const sessions = [{ id: 's-tkt', kind: 'shell-local', repo: 'api', label: 'ticket' }];
  let ticketSeq = 0;
  let fakeTimers;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        ticketSeq += 1;
        if (ticketSeq === 1) return Promise.reject(new TypeError('Failed to fetch'));
        if (ticketSeq === 2) return jsonResp('bad gateway', 502);
        return jsonResp({ ticket: `tok-tkt-${ticketSeq}` });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => { fakeTimers = installFakeTimers(w); },
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-tkt"]').click();
    await settle();
    await settle();
    // Initial network error enters normal 1 s backoff rather than halting at error.
    assert.equal(doc.getElementById('sbar-state').textContent, 'Connecting…');
    assert.equal(sockets.length, 0);
    const t1 = fakeTimers.timers.find((t) => !t.cleared && !t.ran);
    assert.equal(t1.ms, 1000);
    fakeTimers.flush(1000);
    await settle();
    await settle();
    // 502 retries with 2 s exponential backoff.
    const t2 = fakeTimers.timers.find((t) => !t.cleared && !t.ran);
    assert.equal(t2.ms, 2000);
    fakeTimers.flush(2000);
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    assert.deepEqual([...sockets[0].protocols], ['conveyor-term-v1', 'conveyor-ticket-tok-tkt-3']);
    sockets[0].open();

    // 1008 locks and refuses reconnect even after online fires.
    sockets[0].close(1008, 'terminal grant invalid');
    assert.equal(doc.getElementById('sbar-lock').textContent, 'Locked');
    assert.equal(doc.getElementById('btn-unlock-reconnect').hidden, false);
    w.dispatchEvent(new w.Event('online'));
    fakeTimers.flush(8000);
    await settle();
    assert.equal(ticketSeq, 3);
    assert.equal(sockets.length, 1);
  } finally {
    page.close();
  }
});

// Bug it catches (E1, #4501, D2): forceReconnectEntry painted a background connected tab as connecting
// (.dot-warn) and bumped reconnectAttempts before connectSession cancelled it to idle without re-rendering,
// leaving stale chrome and causing a later manual switch to retry non-transient 500 ticket errors.
test('missed wake pong on a connected background tab closes it to idle without bumping reconnectAttempts', async () => {
  const sessions = [
    { id: 's-bg', kind: 'shell-local', repo: 'api', label: 'bg' },
    { id: 's-fg', kind: 'shell-local', repo: 'api', label: 'fg' },
  ];
  const ticketCalls = [];
  let failBgTicket = false;
  let fakeTimers;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        ticketCalls.push(body.sessionId);
        if (body.sessionId === 's-bg' && failBgTicket) return jsonResp('ticket boom', 500);
        return jsonResp({ ticket: `tok-${body.sessionId}-${ticketCalls.length}` });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
    setup: (w) => {
      fakeTimers = installFakeTimers(w);
      Object.defineProperty(w.document, 'visibilityState', { configurable: true, get: () => 'visible' });
    },
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-bg"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[0].open();
    // Switch to s-fg in single-pane mode; s-bg stays connected in the background.
    doc.querySelector('#srail-list .sitem[data-session-id="s-fg"] .sitem-sel').click();
    await settle();
    await settle();
    sockets[1].open();
    assert.equal(sockets[0].readyState, 1);

    // Wake pings both tabs; only foreground s-fg replies with pong.
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    assert.deepEqual(JSON.parse(sockets[0].sent.at(-1)), { type: 'ping' });
    assert.deepEqual(JSON.parse(sockets[1].sent.at(-1)), { type: 'ping' });
    sockets[1].receive('{"type":"pong"}');

    fakeTimers.flush(2000);
    await settle();
    await settle();

    // Background tab closes cleanly to idle with no reconnect ticket or stale .dot-warn chrome.
    assert.equal(sockets[0].readyState, 3);
    assert.equal(sockets[1].readyState, 1);
    assert.equal(sockets.length, 2);
    assert.deepEqual(ticketCalls, ['s-bg', 's-fg']);
    const bgRow = doc.querySelector('#srail-list .sitem[data-session-id="s-bg"]');
    const bgTab = doc.querySelector('.gtab[data-session-id="s-bg"]');
    assert.equal(bgRow.querySelector('.dot').className, 'dot dot-muted');
    assert.equal(bgRow.querySelector('.sitem-sub').textContent, 'Login shell');
    assert.equal(bgTab.querySelector('.dot').className, 'dot dot-muted');

    // Switching back to s-bg treats a 500 ticket error as non-transient initial failure (no backoff retry).
    failBgTicket = true;
    bgRow.querySelector('.sitem-sel').click();
    await settle();
    await settle();
    assert.deepEqual(ticketCalls, ['s-bg', 's-fg', 's-bg']);
    assert.equal(doc.getElementById('sbar-state').textContent, 'Error');
    const pendingRetry = fakeTimers.timers.find((t) => !t.cleared && !t.ran);
    assert.equal(pendingRetry, undefined);
  } finally {
    page.close();
  }
});

// Bug it catches (#4502): Find strip covered row 1, ignored onDidChangeResults live match counts
// (<n> / <total>, 1000+, No matches), or missed Cmd+G / F3 navigation and subscription cleanup.
test('reserved Find strip shows live match counts, handles F3 and Cmd+G, and cleans up on close', async () => {
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({
          mode: 'local',
          enrolled: true,
          unlocked: true,
          sessions: [{ id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' }],
          targets: [],
        });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-1', sessionId: 's-1', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    const findBar = doc.getElementById('find-bar');
    const paneHost = doc.getElementById('pane-host');
    const findInput = doc.getElementById('find-input');
    const findStatus = doc.getElementById('find-status');
    // Reserved strip appears before #pane-host in DOM order.
    assert.ok(findBar.compareDocumentPosition(paneHost) & w.Node.DOCUMENT_POSITION_FOLLOWING);

    doc.querySelector('#srail-list .sitem[data-session-id="s-1"]').click();
    await settle();
    await settle();
    sockets[0].open();

    doc.getElementById('btn-find').click();
    assert.equal(findBar.hidden, false);
    assert.equal(adapters[0].searchResultListeners, 1);
    findInput.value = 'wsUrl';
    findInput.dispatchEvent(new w.Event('input'));
    adapters[0].emitSearchResults({ resultIndex: 2, resultCount: 12 });
    assert.equal(findStatus.hidden, false);
    assert.equal(findStatus.textContent, '3 / 12');

    adapters[0].emitSearchResults({ resultIndex: -1, resultCount: 1000 });
    assert.equal(findStatus.textContent, '1000+');

    adapters[0].emitSearchResults({ resultIndex: -1, resultCount: 0 });
    assert.equal(findStatus.textContent, 'No matches');

    findInput.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'F3', bubbles: true, cancelable: true }));
    assert.equal(adapters[0].findCalls.at(-1).dir, 'next');
    findInput.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'F3', shiftKey: true, bubbles: true, cancelable: true }));
    assert.equal(adapters[0].findCalls.at(-1).dir, 'prev');

    doc.getElementById('btn-find-close').click();
    assert.equal(adapters[0].searchResultListeners, 0);
  } finally {
    page.close();
  }
});

// Bug it catches (#4502): Display popover failed to persist prefs under conveyor-terminal-prefs-1,
// failed to update mounted terminals live, or More menu hid primary 1-click toolbar buttons.
test('Display popover persists prefs live, zooms with Cmd+=/-/0, and More holds secondary actions', async () => {
  const saved = {};
  const clipboard = { writeText: async (t) => { saved.clip = t; } };
  const page = await bootTerminalPage({
    width: 1280,
    clipboard,
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({
          mode: 'local',
          enrolled: true,
          unlocked: true,
          sessions: [{ id: 's-disp', kind: 'shell-local', repo: 'api', label: 'api shell', attachCommand: 'tmux attach -t s-disp' }],
          targets: [],
        });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-d', sessionId: 's-disp', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    // Primary buttons remain direct children of .tbar-right; secondary actions live inside #more-menu.
    for (const id of ['btn-find', 'btn-upload', 'btn-history', 'btn-split', 'btn-display', 'sendkey-menu', 'btn-pulse']) {
      assert.equal(doc.getElementById(id).parentElement.className, 'tbar-right');
    }
    const more = doc.getElementById('more-menu');
    for (const id of ['btn-alerts', 'btn-more-copy-id', 'btn-more-copy-attach', 'btn-more-reset', 'btn-policy']) {
      assert.ok(more.contains(doc.getElementById(id)), `${id} should be inside #more-menu`);
    }

    doc.querySelector('#srail-list .sitem[data-session-id="s-disp"]').click();
    await settle();
    await settle();
    sockets[0].open();

    doc.getElementById('btn-display').click();
    assert.equal(doc.getElementById('display-popover').hidden, false);
    const tabs = doc.querySelector('#display-popover .pop-row');
    assert.equal(tabs.querySelector('span').textContent, 'Tabs');
    tabs.querySelector('[data-tabs="menu"]').click();
    assert.equal(doc.querySelector('#tab-strip #tab-list .gtab.active').dataset.sessionId, 's-disp');
    const firstRow = tabs.nextElementSibling;
    assert.equal(firstRow.querySelector('span').textContent, 'Default view');
    assert.equal(firstRow.querySelector('[data-default-view="terminal"]').getAttribute('aria-pressed'), 'true');
    assert.equal(firstRow.querySelector('[data-default-view="chat"]').getAttribute('aria-pressed'), 'false');
    const prefsBefore = adapters[0].prefsCalls.length;
    firstRow.querySelector('[data-default-view="chat"]').click();
    assert.equal(firstRow.querySelector('[data-default-view="chat"]').getAttribute('aria-pressed'), 'true');
    assert.equal(firstRow.querySelector('[data-default-view="terminal"]').getAttribute('aria-pressed'), 'false');
    assert.equal(adapters[0].prefsCalls.length, prefsBefore, 'changing Default view must not re-apply prefs to open adapters');
    doc.querySelector('#display-popover [data-palette="light"]').click();
    doc.querySelector('#display-popover [data-contrast="enhanced"]').click();
    doc.querySelector('#display-popover [data-cursor="bar"]').click();
    doc.getElementById('btn-display-font-inc').click();
    doc.getElementById('display-ligatures').checked = true;
    doc.getElementById('display-ligatures').dispatchEvent(new w.Event('change'));
    doc.getElementById('display-copy-select').checked = true;
    doc.getElementById('display-copy-select').dispatchEvent(new w.Event('change'));
    doc.getElementById('display-opt-meta').checked = true;
    doc.getElementById('display-opt-meta').dispatchEvent(new w.Event('change'));

    const stored = JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1'));
    assert.deepEqual(stored, {
      palette: 'light',
      fontSize: 16,
      contrast: 'enhanced',
      cursorStyle: 'bar',
      cursorBlink: true,
      ligatures: true,
      copyOnSelect: true,
      macOptionIsMeta: true,
      splitRatio: 50,
      desktopTabs: 'menu',
      tabletTabs: 'phone',
      splitOrientation: 'horizontal',
      mobileSizing: 'auto',
      viewMode: 'chat',
    });
    assert.equal(adapters[0].prefsCalls.at(-1).cursorStyle, 'bar');
    assert.equal(adapters[0].prefsCalls.at(-1).fontSize, 16);

    // Cmd+= / Cmd+- / Cmd+0 inside #pane-host zoom and reset font size.
    const termArea = doc.createElement('textarea');
    adapters[0].el.appendChild(termArea);
    termArea.focus();
    termArea.dispatchEvent(new w.KeyboardEvent('keydown', { key: '=', metaKey: true, bubbles: true, cancelable: true }));
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).fontSize, 17);
    termArea.dispatchEvent(new w.KeyboardEvent('keydown', { key: '-', metaKey: true, bubbles: true, cancelable: true }));
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).fontSize, 16);
    termArea.dispatchEvent(new w.KeyboardEvent('keydown', { key: '0', metaKey: true, bubbles: true, cancelable: true }));
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).fontSize, null);

    // A socket redraw must keep the open project search and its focus.
    doc.querySelector('#tab-list .project-tab').click();
    const menu = doc.getElementById('project-menu');
    const search = menu.querySelector('input');
    search.value = 'api shell';
    search.dispatchEvent(new w.Event('input'));
    sockets[0].receive(JSON.stringify({ type: 'error', message: 'Could not read terminal window size.' }));
    assert.equal(menu.hidden, false);
    assert.equal(doc.activeElement, search);
    assert.equal(search.value, 'api shell');
    assert.equal(menu.querySelector('.menu-session').title, 'api shell');
  } finally {
    page.close();
  }
});

// Bug it catches (#4502): right-click context menu blocked Shift+Right-click native menu, showed Copy link
// when not over a link, or failed to invoke Copy context and Reset terminal.
test('right-click context menu supports Copy link, Copy context, Reset terminal, and Shift+Right-click passthrough', async () => {
  const clips = [];
  const page = await bootTerminalPage({
    width: 1280,
    clipboard: { writeText: async (t) => { clips.push(t); } },
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({
          mode: 'local',
          enrolled: true,
          unlocked: true,
          sessions: [{ id: 's-ctx', kind: 'shell-local', repo: 'api', label: 'api shell', attachCommand: 'tmux attach -t s-ctx' }],
          targets: [],
        });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-c', sessionId: 's-ctx', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-ctx"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const pane = doc.querySelector('#pane-host .pane');
    const menu = doc.getElementById('term-ctx-menu');
    const shiftCtx = new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true, shiftKey: true });
    pane.dispatchEvent(shiftCtx);
    assert.equal(shiftCtx.defaultPrevented, false);
    assert.equal(menu.hidden, true);

    adapters[0].recentContext = 'row 1\nrow 2';
    adapters[0].linkAtEvent = null;
    const plainCtx = new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true });
    pane.dispatchEvent(plainCtx);
    assert.equal(plainCtx.defaultPrevented, true);
    assert.equal(menu.hidden, false);
    assert.equal(doc.getElementById('ctx-copy-link').hidden, true);
    assert.equal(doc.getElementById('ctx-copy-sel').disabled, true);
    doc.getElementById('ctx-copy-context').click();
    await settle();
    assert.equal(clips.at(-1), 'row 1\nrow 2');

    adapters[0].linkAtEvent = { copyText: 'src/a.ts:42', href: '/api/terms/s-ctx/file?path=src%2Fa.ts&line=42#L42' };
    pane.dispatchEvent(new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
    assert.equal(doc.getElementById('ctx-copy-link').hidden, false);
    doc.getElementById('ctx-copy-link').click();
    await settle();
    assert.equal(clips.at(-1), 'src/a.ts:42');

    pane.dispatchEvent(new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
    doc.getElementById('ctx-reset-term').click();
    assert.equal(adapters[0].resetModesCalls, 1);

    pane.dispatchEvent(new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
    doc.getElementById('ctx-clear-scroll').click();
    assert.equal(adapters[0].clearScrollbackCalls, 1);
  } finally {
    page.close();
  }
});

// Bug it catches (#4502, E1): right-click Paste passed a partial ctx without setErr/setModalState/fetchJson
// and threw TypeError when clipboard was unavailable/empty or held an image.
test('right-click Paste opens paste box on empty clipboard and uploads images via real termUi ctx', async () => {
  let clipMode = 'empty';
  let imagePosts = 0;
  const page = await bootTerminalPage({
    width: 1280,
    clipboard: {
      read: async () => {
        if (clipMode === 'empty') return [];
        const blob = new Blob([new Uint8Array([1, 2, 3])], { type: 'image/png' });
        return [{ types: ['image/png'], getType: async () => blob }];
      },
    },
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({
          mode: 'local',
          enrolled: true,
          unlocked: true,
          sessions: [{ id: 's-pst', kind: 'shell-local', repo: 'api', label: 'api shell' }],
          targets: [],
        });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok-p', sessionId: 's-pst', expiresIn: 15 });
      }
      if (url === '/api/terms/s-pst/image' && method === 'POST') {
        imagePosts += 1;
        return jsonResp({ path: '/tmp/clip.png' });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-pst"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const pane = doc.querySelector('#pane-host .pane');
    pane.dispatchEvent(new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
    doc.getElementById('ctx-paste').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('modal-paste').hidden, false);
    doc.getElementById('paste-cancel').click();
    assert.equal(doc.getElementById('modal-paste').hidden, true);

    clipMode = 'image';
    pane.dispatchEvent(new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
    doc.getElementById('ctx-paste').click();
    await settle();
    await settle();
    assert.equal(imagePosts, 1);
    assert.equal(adapters[0].pasteCalls.at(-1), '/tmp/clip.png ');
  } finally {
    page.close();
  }
});

// Bug it catches (#4502, E5/E6): selecting a key from More -> Send key left #more-menu open,
// syncMoreMenu left Copy attach enabled after a 1008 lock, and late clipboard resolutions wrote stale notices.
test('More Send key closes #more-menu and async copy suppresses notices after tab switch, close, or 1008 lock', async () => {
  let pendingWrite;
  const page = await bootTerminalPage({
    width: 1024,
    setup(w) {
      w.matchMedia = query => ({ matches: query === '(pointer: coarse)', addEventListener() {}, removeEventListener() {} });
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ tabletTabs: 'groups' }));
    },
    clipboard: {
      writeText: () => new Promise((resolve) => { pendingWrite = resolve; }),
    },
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({
          mode: 'local',
          enrolled: true,
          unlocked: true,
          sessions: [
            { id: 's-a', kind: 'shell-local', repo: 'api', label: 'api A', attachCommand: 'tmux attach -t s-a' },
            { id: 's-b', kind: 'shell-local', repo: 'api', label: 'api B', attachCommand: 'tmux attach -t s-b' },
          ],
          targets: [],
        });
      }
      if (url === '/api/terms/kill' && method === 'POST') {
        return jsonResp({ ok: true });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        const body = JSON.parse(opts.body);
        return jsonResp({ ticket: `tok-${body.sessionId}`, sessionId: body.sessionId, expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-a"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // E5: clicking a Send key chord closes both #sendkey-menu and #more-menu.
    const more = doc.getElementById('more-menu');
    const sendkey = doc.getElementById('sendkey-menu');
    assert.ok(more.contains(sendkey), 'Groups on a tablet keeps Send key in More');
    more.open = true;
    sendkey.open = true;
    doc.querySelector('.sendkey-btn[data-key="Ctrl+C"]').click();
    assert.equal(sendkey.open, false);
    assert.equal(more.open, false);

    // E6: late resolution after tab switch writes no notice.
    const notice = doc.getElementById('term-notice');
    const noticeText = doc.getElementById('term-notice-text');
    doc.getElementById('btn-more-copy-id').disabled = false;
    doc.getElementById('btn-more-copy-id').click();
    const resolveSwitch = pendingWrite;
    doc.querySelector('#srail-list .sitem[data-session-id="s-b"]').click();
    await settle();
    await settle();
    sockets[1].open();
    resolveSwitch();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(noticeText.textContent, '');

    // E6: late resolution after closing the session via context menu writes no notice.
    adapters[1].recentContext = 'closing output';
    doc.querySelector('#pane-host .pane[data-session-id="s-b"]').dispatchEvent(new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true }));
    doc.getElementById('ctx-copy-context').click();
    const resolveClose = pendingWrite;
    doc.querySelector('#tab-list .gtab[data-session-id="s-b"] .gtab-close').click();
    doc.getElementById('end-confirm').click();
    await settle();
    await settle();
    assert.equal(adapters[1].disposed, true);
    resolveClose();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(noticeText.textContent, '');

    // E6: late resolution after 1008 lock writes no notice and Copy attach is disabled.
    doc.getElementById('btn-more-copy-attach').disabled = false;
    doc.getElementById('btn-more-copy-attach').click();
    const resolveLock = pendingWrite;
    sockets[0].close(1008, 'terminal grant invalid');
    await settle();
    assert.equal(doc.getElementById('btn-more-copy-attach').disabled, true);
    notice.hidden = true;
    noticeText.textContent = '';
    resolveLock();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(noticeText.textContent, '');
  } finally {
    page.close();
  }
});

// Bug it catches (#4504): Start fresh stayed hidden or posted the wrong payload for exited Foremen,
// Fast lanes, Research lanes, local shells, or remote build-host shells.
test('Start fresh launches replacements for exited Foreman, Fast lane, Research lane, local shell, and remote shell', async () => {
  const sessions = [
    { id: 's-fm', kind: 'foreman', repo: 'api', cli: 'claude', mode: 'yolo', label: 'api foreman (claude)', dead: true, exitStatus: 0 },
    { id: 's-fast', kind: 'lane-fast', repo: 'api', cli: 'codex', mode: 'yolo', label: 'api fast lane (codex)', dead: true, exitStatus: 0 },
    { id: 's-res', kind: 'lane-research', repo: 'api', cli: 'claude', mode: 'auto', label: 'api research lane (claude)', dead: true, exitStatus: 1 },
    { id: 's-loc', kind: 'shell-local', repo: 'api', label: 'api shell', dead: true, exitStatus: 130 },
    { id: 'host-ct-rem', kind: 'shell-host', repo: 'api', host: 'buildbox', label: 'api (buildbox shell)', dead: true, exitStatus: 2 },
  ];
  const expected = [
    ['s-fm', { kind: 'foreman', repo: 'api', cli: 'claude', new: true, mode: 'yolo' }],
    ['s-fast', { kind: 'lane-fast', repo: 'api', cli: 'codex', mode: 'yolo' }],
    ['s-res', { kind: 'lane-research', repo: 'api', cli: 'claude', mode: 'auto' }],
    ['s-loc', { kind: 'shell-local', repo: 'api' }],
    ['host-ct-rem', { kind: 'shell-host', repo: 'api' }],
  ];
  const createdPayloads = [];
  let seq = 0;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url.endsWith('/history?lines=2000') && method === 'GET') {
        return jsonResp({ lines: ['done'], historySize: 0, alternateOn: false });
      }
      if (url === '/api/terms' && method === 'POST') {
        const body = JSON.parse(opts.body);
        createdPayloads.push(body);
        seq += 1;
        return jsonResp({ id: `s-new-${seq}`, ...body, label: `new ${seq}`, dead: false, exitStatus: null }, 201);
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: 'tok', expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { doc } = page;
    for (const [sid] of expected) {
      doc.querySelector(`#srail-list .sitem[data-session-id="${sid}"]`).click();
      await settle();
      await settle();
      const btn = doc.getElementById('btn-banner-new');
      assert.equal(btn.hidden, false, `Start fresh should be visible for ${sid}`);
      assert.equal(btn.disabled, false, `Start fresh should be enabled for ${sid}`);
      btn.click();
      await settle();
      await settle();
    }
    assert.deepEqual(createdPayloads, expected.map(([, p]) => p));
  } finally {
    page.close();
  }
});

// Bug it catches (#4504): Clear exited stayed visible at 0 dead sessions, Cancel sent a request, Remove N
// failed to post to /api/terms/prune and refresh, or skipped sessions were silently ignored.
test('Clear exited hides at zero, confirms inline without sending on Cancel, posts prune, refreshes, and reports skipped', async () => {
  let sessions = [
    { id: 's-live', kind: 'shell-local', repo: 'api', label: 'api live', dead: false, exitStatus: null },
  ];
  const pruneCalls = [];
  let getCount = 0;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        getCount += 1;
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/prune' && method === 'POST') {
        pruneCalls.push(JSON.parse(opts.body));
        sessions = [{ id: 's-live', kind: 'shell-local', repo: 'api', label: 'api live', dead: false, exitStatus: null }];
        return jsonResp({ killed: ['s-d1'], skipped: [{ sessionId: 's-d2', reason: 'live' }] });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc } = page;
    const trigger = doc.getElementById('btn-clear-exited');
    const pop = doc.getElementById('clear-exited-pop');
    assert.equal(trigger.hidden, true);
    assert.equal(pop.hidden, true);

    sessions = [
      { id: 's-live', kind: 'shell-local', repo: 'api', label: 'api live', dead: false, exitStatus: null },
      { id: 's-d1', kind: 'lane-fast', repo: 'api', cli: 'claude', label: 'api fast lane (claude)', dead: true, exitStatus: 0 },
      { id: 's-d2', kind: 'shell-local', repo: 'api', label: 'api shell', dead: true, exitStatus: 130 },
    ];
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    await settle();
    assert.equal(trigger.hidden, false);
    assert.equal(trigger.textContent, 'Clear exited (2)');
    assert.equal(pop.hidden, true);

    trigger.click();
    assert.equal(pop.hidden, false);
    assert.equal(trigger.getAttribute('aria-expanded'), 'true');
    assert.equal(doc.getElementById('clear-exited-title').textContent, 'Remove 2 exited sessions?');
    assert.equal(doc.getElementById('btn-clear-exited-confirm').textContent, 'Remove 2');
    const rows = [...doc.querySelectorAll('#clear-exited-list li')].map((li) => li.textContent);
    assert.equal(rows.length, 2);
    assert.match(rows[0], /exit 0$/);
    assert.match(rows[1], /exit 130$/);

    doc.getElementById('btn-clear-exited-cancel').click();
    assert.equal(pop.hidden, true);
    assert.equal(trigger.getAttribute('aria-expanded'), 'false');
    assert.equal(pruneCalls.length, 0);

    trigger.click();
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    assert.equal(pop.hidden, true);
    assert.equal(pruneCalls.length, 0);

    trigger.click();
    const getsBefore = getCount;
    doc.getElementById('btn-clear-exited-confirm').click();
    await settle();
    await settle();
    assert.deepEqual(pruneCalls, [{ sessionIds: ['s-d1', 's-d2'] }]);
    assert.equal(pop.hidden, true);
    assert.equal(getCount, getsBefore + 1);
    assert.equal(trigger.hidden, true);
    assert.match(doc.getElementById('term-notice-text').textContent, /Cleared 1 exited session; kept 1 \(live\)\./);
  } finally {
    page.close();
  }
});

// Bug it catches (#4505): done unread pip clearing while hidden/unfocused, missing pane badge/note,
// notification leaking raw note, live OSC title overwriting label, or stale rename response mutating state.
test('done unread pip, pane badge, sanitized note, live OSC title, and inline rename follow visibility and stale guards', async () => {
  const sessions = [
    {
      id: 's-wait',
      cli: 'claude',
      label: 'foreman (claude)',
      agentState: 'waiting',
      agentDetail: 'permission',
      agentNote: '\u202eBash: git push origin main',
      paneCount: 3,
      agentPaneIndex: 2,
    },
    {
      id: 's-done',
      cli: 'codex',
      label: 'research (codex)',
      agentState: 'done',
      agentDoneAt: '2026-12-29T12:00:00Z',
      agentNote: 'Verified terminal-ws.js',
    },
  ];
  const notes = [];
  let hidden = true;
  let focused = false;
  let renameDeferred = null;
  let ticketSeq = 0;
  const page = await bootTerminalPage({
    width: 1280,
    setup: (w) => {
      captureActivityTimer(w);
      Object.defineProperty(w.document, 'hidden', { configurable: true, get: () => hidden });
      Object.defineProperty(w.document, 'visibilityState', { configurable: true, get: () => (hidden ? 'hidden' : 'visible') });
      w.document.hasFocus = () => focused;
      w.Notification = class FakeNotification {
        constructor(title, opts) { notes.push({ title, body: opts?.body || '' }); }
        static permission = 'granted';
      };
      w.localStorage.setItem('conveyor-board-layout-2', JSON.stringify({ notify: { enabled: true, events: { needs: false, suite: false, idle: false, terminal: true } } }));
    },
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: sessions.map(s => ({ ...s })), targets: [], foremen: [] });
      }
      if (url === '/api/terms?state=1') return jsonResp({ sessions: sessions.map(s => ({ ...s })) });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: `t-${++ticketSeq}` });
      if (url === '/api/terms/rename') {
        const body = JSON.parse(opts.body);
        if (renameDeferred) return renameDeferred.promise;
        const target = sessions.find(s => s.id === body.sessionId);
        if (target) target.label = body.label;
        return jsonResp({ sessionId: body.sessionId, label: body.label });
      }
      if (url === '/api/terms/lock') return jsonResp({ unlocked: false });
      return jsonResp({});
    },
  });
  try {
    const { w, doc, adapters } = page;
    // Multi-pane waiting badge and sanitized 1-line note appear on tab/rail; no bidi char rendered.
    const waitTab = doc.querySelector('.gtab[data-session-id="s-wait"]');
    const waitRow = doc.querySelector('.sitem[data-session-id="s-wait"]');
    assert.equal(waitTab.querySelector('.pane-pill.warn').textContent, '3 panes');
    assert.equal(waitRow.querySelector('.pane-pill.warn').textContent, '3 panes');
    assert.equal(waitRow.querySelector('.sitem-note').textContent, 'Bash: git push origin main');
    assert.match(waitRow.querySelector('.sitem-sub').textContent, /\(pane 2\/3\)/);

    // Done renders Finished turn with lavender dot (never green dot-ok) and unread pip.
    const doneRow = doc.querySelector('.sitem[data-session-id="s-done"]');
    const doneTab = doc.querySelector('.gtab[data-session-id="s-done"]');
    assert.ok(doneRow.querySelector('.dot-done'));
    assert.equal(doneRow.querySelector('.dot-ok'), null);
    assert.equal(doneRow.querySelector('.sitem-state').textContent, 'Finished turn');
    assert.ok(doneRow.querySelector('.unread-pip'));
    assert.ok(doneTab.querySelector('.unread-pip'));

    // Opening while hidden/unfocused must NOT clear unread pip (even once WebSocket connects).
    doneRow.querySelector('.sitem-sel').click();
    await settle();
    page.sockets[0].open();
    await settle();
    assert.ok(doc.querySelector('.sitem[data-session-id="s-done"] .unread-pip'));

    // Becoming visible and focused clears the unread pip on the active session without clicking the tab again.
    hidden = false;
    focused = true;
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    assert.equal(doc.querySelector('.sitem[data-session-id="s-done"] .unread-pip'), null);
    assert.equal(doc.querySelector('.gtab[data-session-id="s-done"] .unread-pip'), null);

    // Bug it catches (#4505 E2): activityPoll transitioning the active, focused, visible session from working -> done
    // must acknowledge it before refreshing markers so .unread-pip does not stick.
    sessions[1] = { ...sessions[1], agentState: 'working', agentDoneAt: '' };
    await w.activityTimer.fn();
    sessions[1] = { ...sessions[1], agentState: 'done', agentDoneAt: '2026-12-29T13:00:00Z' };
    await w.activityTimer.fn();
    assert.equal(doc.querySelector('.sitem[data-session-id="s-done"] .unread-pip'), null);
    assert.equal(doc.querySelector('.gtab[data-session-id="s-done"] .unread-pip'), null);

    // Bug it catches (#4505 E2): visibilitychange while refreshOnReturn is throttled must still clear .unread-pip.
    hidden = false;
    focused = false;
    sessions[1] = { ...sessions[1], agentState: 'done', agentDoneAt: '2026-12-29T14:00:00Z', agentJustDone: true };
    await w.activityTimer.fn();
    assert.ok(doc.querySelector('.sitem[data-session-id="s-done"] .unread-pip'));
    hidden = true;
    doc.dispatchEvent(new w.Event('visibilitychange'));
    hidden = false;
    focused = true;
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    assert.equal(doc.querySelector('.sitem[data-session-id="s-done"] .unread-pip'), null);

    // Bug it catches (#4505 E11): hidden 0x0 iframe viewport inside an inactive Board tab must not clear .unread-pip
    // even while document.hidden is false and document.hasFocus() is true.
    Object.defineProperty(w, 'innerWidth', { configurable: true, writable: true, value: 0 });
    Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 0 });
    sessions[1] = { ...sessions[1], agentState: 'done', agentDoneAt: '2026-12-29T15:00:00Z' };
    await w.activityTimer.fn();
    assert.ok(doc.querySelector('.sitem[data-session-id="s-done"] .unread-pip'));
    Object.defineProperty(w, 'innerWidth', { configurable: true, writable: true, value: 1280 });
    Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 800 });
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    assert.equal(doc.querySelector('.sitem[data-session-id="s-done"] .unread-pip'), null);

    // onTitleChange shows secondary live title subtitle without overwriting manual label.
    const adapter = adapters.at(-1);
    adapter.emitTitle('gap-analysis');
    await settle();
    const tabLabel = () => doc.querySelector('.gtab[data-session-id="s-done"] .gtab-sel').children[1].textContent;
    assert.equal(tabLabel(), 'research (codex)');
    assert.match(doc.querySelector('.sitem[data-session-id="s-done"] .sitem-live-title').textContent, /Live title: gap-analysis/);

    // Inline rename updates label on success, and ignores stale answer after close/cancel.
    doc.getElementById('more-menu').open = true;
    doc.getElementById('more-menu').dispatchEvent(new w.Event('toggle'));
    doc.getElementById('btn-more-rename').click();
    assert.equal(doc.getElementById('rename-popover').hidden, false);
    doc.getElementById('rename-input').value = 'research (renamed)';
    doc.getElementById('form-rename').dispatchEvent(new w.Event('submit', { cancelable: true }));
    await settle();
    assert.equal(tabLabel(), 'research (renamed)');
    assert.match(doc.querySelector('.sitem[data-session-id="s-done"] .sitem-live-title').textContent, /gap-analysis/);

    // Transitioning s-done -> waiting emits compact "<session> needs input (<detail>)" without leaking agentNote.
    const nextPoll = [
      sessions[0],
      { ...sessions[1], agentState: 'waiting', agentDetail: 'question', agentNote: 'SECRET_CMD_TOKEN' },
    ];
    w.DASH_TERM_STATUS.syncActivity({
      unlocked: true,
      unloading: false,
      activeId: 's-wait',
      splitIds: null,
      tabs: new Map(),
      sessions: nextPoll,
    });
    // The first note is of the turn that finished above while the page had no focus.
    assert.deepEqual(notes.map(n => n.body), ['research (codex) finished its turn', 'research (renamed) needs input (question)']);

    // Stale rename response after Cancel must not mutate label.
    let resolveRename;
    renameDeferred = { promise: new Promise(r => { resolveRename = r; }) };
    doc.getElementById('btn-more-rename').click();
    doc.getElementById('rename-input').value = 'stale-name';
    doc.getElementById('form-rename').dispatchEvent(new w.Event('submit', { cancelable: true }));
    doc.getElementById('rename-cancel').click();
    resolveRename(jsonResp({ sessionId: 's-done', label: 'stale-name' }));
    await settle();
    assert.equal(tabLabel(), 'research (renamed)');
  } finally {
    page.close();
  }
});

// Bug it catches (#4505 E4): switching the rename popover to another split pane while a rename POST is in flight
// let the first pane's settlement close or write its error into the second pane's dialog.
test('split-pane rename invalidates an in-flight request when opening rename for another pane', async () => {
  const sessions = [
    { id: 's-p1', cli: 'claude', label: 'pane one' },
    { id: 's-p2', cli: 'codex', label: 'pane two' },
  ];
  const pending = [];
  let ticketSeq = 0;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: sessions.map(s => ({ ...s })), targets: [], foremen: [] });
      }
      if (url === '/api/terms?state=1') return jsonResp({ sessions: sessions.map(s => ({ ...s })) });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: `t-${++ticketSeq}` });
      if (url === '/api/terms/rename') {
        return new Promise((resolve) => pending.push(resolve));
      }
      return jsonResp({});
    },
  });
  try {
    const { doc, w } = page;
    doc.querySelector('.sitem[data-session-id="s-p1"] .sitem-sel').click();
    await settle();
    doc.getElementById('btn-split').click();
    await settle();
    assert.equal(doc.querySelector('.pane-menu-btn'), null);
    const openRename = (id) => {
      doc.querySelector(`.pane[data-session-id="${id}"] .pane-act-menu`).click();
      doc.getElementById('pane-menu-rename').click();
    };
    const submitRename = (val) => {
      doc.getElementById('rename-input').value = val;
      doc.getElementById('form-rename').dispatchEvent(new w.Event('submit', { cancelable: true }));
    };

    // Success of pane 1 after opening pane 2 must not close pane 2's dialog or rename pane 1.
    openRename('s-p1');
    submitRename('pane one new');
    openRename('s-p2');
    assert.equal(doc.getElementById('rename-popover').hidden, false);
    assert.equal(doc.getElementById('rename-input').value, 'pane two');
    pending[0](jsonResp({ sessionId: 's-p1', label: 'pane one new' }));
    await settle();
    assert.equal(doc.getElementById('rename-popover').hidden, false);
    assert.equal(doc.getElementById('rename-input').value, 'pane two');
    assert.equal(doc.getElementById('rename-error').hidden, true);
    assert.equal(doc.querySelector('.gtab[data-session-id="s-p1"] .gtab-sel').children[1].textContent, 'pane one');

    // Error of pane 2 after reopening pane 1 must not show inside pane 1's dialog.
    submitRename('pane two new');
    openRename('s-p1');
    pending[1](jsonResp({ error: 'boom' }, 500));
    await settle();
    assert.equal(doc.getElementById('rename-popover').hidden, false);
    assert.equal(doc.getElementById('rename-error').hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#4505 F3): clicking a split pane's .pane-act-menu stops pointerdown propagation so the
// document outside-click handler never closes #rename-popover, and closeOtherMenus left it open covering
// #pane-menu and intercepting the first Escape press.
test('opening split pane menu closes rename popover so Escape closes the menu', async () => {
  const sessions = [
    { id: 's-m1', cli: 'claude', label: 'pane one' },
    { id: 's-m2', cli: 'codex', label: 'pane two' },
  ];
  let ticketSeq = 0;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: sessions.map(s => ({ ...s })), targets: [], foremen: [] });
      }
      if (url === '/api/terms?state=1') return jsonResp({ sessions: sessions.map(s => ({ ...s })) });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: `t-${++ticketSeq}` });
      return jsonResp({});
    },
  });
  try {
    const { doc, w } = page;
    doc.querySelector('.sitem[data-session-id="s-m1"] .sitem-sel').click();
    await settle();
    doc.getElementById('btn-split').click();
    await settle();
    const menuBtn1 = doc.querySelector('.pane[data-session-id="s-m1"] .pane-act-menu');
    const menuBtn2 = doc.querySelector('.pane[data-session-id="s-m2"] .pane-act-menu');
    menuBtn1.click();
    doc.getElementById('pane-menu-rename').click();
    assert.equal(doc.getElementById('rename-popover').hidden, false);

    // Match real browser event order: pointerdown is stopped by terminal-split.js before click opens #pane-menu.
    menuBtn2.dispatchEvent(new w.Event('pointerdown', { bubbles: true }));
    menuBtn2.click();
    assert.equal(doc.getElementById('rename-popover').hidden, true);
    assert.equal(doc.getElementById('pane-menu').hidden, false);
    assert.equal(doc.activeElement, doc.getElementById('pane-menu-rename'));

    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(doc.getElementById('pane-menu').hidden, true);
    assert.equal(doc.activeElement, menuBtn2);
  } finally {
    page.close();
  }
});

// Bug it catches (#4762): the unread mark went with the state done, a turn whose end the program itself reported said
// "Finished turn" for good, the end of the turn gave no alert, or the change to idle gave one. Also: a turn that only the
// program reported gave no alert, or one that the server told too gave two.
test('a finished turn alerts once, becomes Idle at a poll, and keeps its unread mark until the session is opened', async () => {
  const sessions = [
    { id: 's-hook', cli: 'codex', label: 'hook', agentState: 'working' },
    { id: 's-live', cli: 'opencode', label: 'live', agentState: 'idle' },
    { id: 's-other', cli: 'claude', label: 'other', agentState: 'idle' },
  ];
  const notes = [];
  let ticketSeq = 0;
  const page = await bootTerminalPage({
    width: 1280,
    setup: (w) => {
      captureActivityTimer(w);
      w.document.hasFocus = () => true;
      w.Notification = class FakeNotification {
        constructor(title, opts) { notes.push([title, opts.body]); }
        static permission = 'granted';
      };
      w.localStorage.setItem('conveyor-board-layout-2', JSON.stringify({ notify: { enabled: true, events: { needs: false, suite: false, idle: false, terminal: true } } }));
    },
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return { ...jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: sessions.map(s => ({ ...s })), targets: [], foremen: [] }),
          headers: new Map([['X-Host-Time', String(Date.now() + 3600_000)]]) };
      }
      if (url.startsWith('/api/terms?state=1')) return jsonResp({ doneSec: 60, sessions: sessions.map(s => ({ ...s })) });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: `t-${++ticketSeq}` });
      return jsonResp({});
    },
  });
  try {
    const { doc, w, adapters, sockets } = page;
    const row = id => doc.querySelector(`.sitem[data-session-id="${id}"]`);
    const shown = id => [row(id).querySelector('.sitem-state').textContent, Boolean(row(id).querySelector('.unread-pip')),
      Boolean(doc.querySelector(`.gtab[data-session-id="${id}"] .unread-pip`))];
    const open = async (id) => {
      row(id).querySelector('.sitem-sel').click();
      await settle();
    };
    await open('s-live');
    sockets.at(-1).open();
    await settle();
    const live = adapters.at(-1);
    await open('s-other');
    live.emitProgramStatus({ state: 'working' });
    live.emitProgramStatus({ state: 'done' });
    sessions[0] = { ...sessions[0], agentState: 'done', agentDoneAt: '2026-12-29T12:00:00Z', agentJustDone: true };
    await w.activityTimer.fn();
    assert.deepEqual(shown('s-hook'), ['Finished turn', true, true]);
    assert.deepEqual(shown('s-live'), ['Finished turn', true, true]);
    // The server never gives an end for s-live: the program's own report is the only source of its alert.
    const liveNote = ['Finished turn', 'live finished its turn'];
    assert.deepEqual(notes, [liveNote, ['Finished turn', 'hook finished its turn']]);
    // Two more panes finish between two polls while a fourth works: an alert for each, and the mark stays.
    sessions[0] = { ...sessions[0], agentState: 'working', paneCount: 4, agentDoneAt: '2026-12-29T12:00:02Z',
      agentMoreDone: [{ agentDoneAt: '2026-12-29T12:00:01Z', agentJustDone: true }, { agentDoneAt: '2026-12-29T12:00:00Z', agentJustDone: true }] };
    await w.activityTimer.fn();
    assert.deepEqual(shown('s-hook'), ['Working', true, true]);
    const allNotes = [liveNote, ...Array(3).fill(['Finished turn', 'hook finished its turn'])];
    assert.deepEqual(notes, allNotes);

    const realNow = w.Date.now;
    const now = realNow() + 61_000;
    w.Date.now = () => now;
    // The page sees the last turn of s-other first as idle, as after a time in the background: no alert.
    sessions[0] = { ...sessions[0], agentState: 'idle', agentJustDone: undefined };
    sessions[2] = { ...sessions[2], agentDoneAt: '2026-12-29T12:00:30Z' };
    w.document.hasFocus = () => false;
    await w.activityTimer.fn();
    w.document.hasFocus = () => true;
    assert.deepEqual(shown('s-hook'), ['Idle', true, true]);
    assert.deepEqual(shown('s-live'), ['Idle', true, true]);
    assert.deepEqual(notes, allNotes);

    // The program's own idle report after the turn keeps the mark too.
    live.emitProgramStatus({ state: 'idle' });
    assert.deepEqual(shown('s-live'), ['Idle', true, true]);

    // A report that comes late: the page counted a new minute, though the server already said idle.
    w.Date.now = realNow;
    live.emitProgramStatus({ state: 'working' });
    assert.deepEqual(shown('s-live'), ['Working', true, true], 'a new turn keeps the mark of the last one');
    live.emitProgramStatus({ state: 'done' });
    sessions[1] = { ...sessions[1], agentDoneAt: '2026-12-29T12:00:00Z' };
    await w.activityTimer.fn();
    assert.deepEqual(shown('s-live'), ['Idle', true, true]);

    // The hooks give the server the same turn that the program reported, by a host clock an hour ahead: one alert.
    live.emitProgramStatus({ state: 'working' });
    notes.length = 0;
    live.emitProgramStatus({ state: 'done' });
    assert.deepEqual(notes, [liveNote]);
    const hostEnd = new Date(realNow() + 3600_000).toISOString().replace(/\.\d+Z$/, 'Z');
    sessions[1] = { ...sessions[1], agentState: 'done', agentDoneAt: hostEnd, agentJustDone: true };
    await w.activityTimer.fn();
    assert.deepEqual(notes, [liveNote]);
    sessions[1] = { ...sessions[1], agentState: 'idle', agentJustDone: undefined };
    await w.activityTimer.fn();

    for (const id of ['s-hook', 's-live']) {
      const before = sockets.length;
      await open(id);
      if (sockets.length > before) sockets.at(-1).open();
      await w.activityTimer.fn();
      assert.deepEqual(shown(id), ['Idle', false, false], id);
    }

    // The panes with the newer turns close after the owner opened the session: the older turn is not unread again.
    // In s-live, another pane finishes a turn after the one that the program reported: that one is unread.
    await open('s-other');
    sessions[0] = { ...sessions[0], paneCount: 2, agentDoneAt: '2026-12-29T12:00:00Z', agentMoreDone: undefined };
    sessions[1] = { ...sessions[1], paneCount: 2, agentDoneAt: '2026-12-29T12:10:00Z', agentMoreDone: [{ agentDoneAt: '2026-12-29T12:00:00Z' }] };
    await w.activityTimer.fn();
    assert.deepEqual(shown('s-hook'), ['Idle', false, false]);
    assert.deepEqual(shown('s-live'), ['Idle', true, true]);

    // Bug it catches: a pane finishes in the same second as one that the owner saw and that closed. The turn took the key
    // of the closed pane's turn, so it gave no alert and no unread mark.
    notes.length = 0;
    const end = { agentState: 'done', agentDoneAt: '2026-12-29T12:20:00Z', agentJustDone: true };
    sessions[0] = { ...sessions[0], ...end, agentDonePane: '%1' };
    await w.activityTimer.fn();
    assert.equal(notes.length, 1);
    await open('s-hook');
    await w.activityTimer.fn();
    await open('s-other');
    assert.deepEqual(shown('s-hook'), ['Finished turn', false, false]);
    sessions[0] = { ...sessions[0], paneCount: undefined, agentDonePane: '%2' };
    await w.activityTimer.fn();
    assert.equal(notes.length, 2);
    assert.deepEqual(shown('s-hook'), ['Finished turn', true, true]);
  } finally {
    page.close();
  }
});

// Bug it catches: v1.68.0 saved a turn that the owner saw with no pane id, so after the upgrade the same turn was unread.
test('a finished turn that the owner saw before the upgrade stays read, and a later one is unread', async () => {
  const end = '2026-12-29T12:00:00Z';
  const done = { cli: 'codex', agentState: 'idle', agentDoneAt: end, agentDonePane: '%1' };
  const sessions = [
    { id: 's-other', cli: 'claude', label: 'other', agentState: 'idle' },
    { ...done, id: 's-seen', label: 'seen' },
    { ...done, id: 's-later', label: 'later', agentDoneAt: '2026-12-29T12:00:01Z' },
  ];
  const page = await bootTerminalPage({
    width: 1280,
    setup: (w) => {
      w.localStorage.setItem('conveyor-terminal-unread-done-1', JSON.stringify([`s-seen|${end}`, `s-later|${end}`]));
    },
    fetchHandler: (url) => (url === '/api/terms'
      ? jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] })
      : jsonResp({})),
  });
  try {
    const unread = id => Boolean(page.doc.querySelector(`.sitem[data-session-id="${id}"] .unread-pip`));
    assert.deepEqual(['s-seen', 's-later'].map(unread), [false, true]);
  } finally {
    page.close();
  }
});

// Bug it catches: the end of a turn that came only as OSC 7501 bytes gave no alert, or gave none on a device with a push
// subscription, where the server has no such turn to push, also when a CLI with hooks works in the pane (F2). Or a turn
// that the server does push gave a second alert here (F3), or a turn that the owner saw gave one after they left.
test('OSC 7501 working then done from a background session alerts once, also with a push subscription', async () => {
  const sessions = [
    { id: 's-osc', cli: 'opencode', label: 'osc', agentState: 'working', agentSource: 'pane' },
    { id: 's-hooked', cli: 'codex', label: 'hooked', agentState: 'working', agentSource: 'hook' },
    { id: 's-split', cli: 'codex', label: 'split', agentState: 'working', agentSource: 'hook', paneCount: 2 },
    { id: 's-seen', cli: 'codex', label: 'seen', agentState: 'working', agentSource: 'hook' },
    { id: 's-front', cli: 'claude', label: 'front', agentState: 'idle' },
  ];
  const real = [];
  let alerts;
  const page = await bootTerminalPage({
    width: 1280,
    setup: (w) => {
      loadRealAdapter(w, real);
      captureActivityTimer(w);
      w.document.hasFocus = () => true;
      alerts = installNotifyStub(w, 'granted');
      w.pushManager = { subscribe: async () => null, getSubscription: async () => ({ endpoint: 'https://web.push.apple.com/term-sub-1' }) };
      w.localStorage.setItem(boardKey, JSON.stringify({ notify: { enabled: true, events: { needs: false, suite: false, idle: false, terminal: true } } }));
    },
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return { ...jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: structuredClone(sessions), targets: [], foremen: [] }),
          headers: new Map([['X-Host-Time', String(Date.now())]]) };
      }
      if (url.startsWith('/api/terms?state=1')) return jsonResp({ doneSec: 60, sessions: structuredClone(sessions) });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 't-1' });
      return jsonResp({});
    },
  });
  try {
    const { doc, w, sockets } = page;
    const open = async (id) => {
      doc.querySelector(`.sitem[data-session-id="${id}"] .sitem-sel`).click();
      await settle();
      sockets.at(-1).open();
      await settle();
      return { socket: sockets.at(-1), adapter: real.at(-1) };
    };
    const enc = new TextEncoder();
    const turn = async ({ socket, adapter }) => {
      for (const state of ['working', 'done']) socket.receive(enc.encode(`\x1b]7501;state=${state}\x1b\\`));
      await new Promise((resolve) => { adapter.write(enc.encode(' '), resolve); }); // xterm has read all before it
    };
    const osc = await open('s-osc');
    const hooked = await open('s-hooked');
    const split = await open('s-split');
    await turn(await open('s-seen'));
    await open('s-front');
    await turn(osc);
    await turn(hooked);
    await turn(split);
    // The hook of the split session's CLI gives the same turn to the server, which pushes it. No hook gives the others.
    const end = new Date().toISOString().replace(/\.\d+Z$/, 'Z');
    Object.assign(sessions[2], { agentState: 'done', agentDoneAt: end, agentJustDone: true });
    const bodies = () => alerts.created.map((a) => a.opts.body);
    await w.activityTimer.fn();
    assert.equal(doc.querySelector('.sitem[data-session-id="s-hooked"] .sitem-state').textContent, 'Finished turn');
    assert.deepEqual(bodies(), ['osc finished its turn']);
    // The tab is hidden while the report waits for the server.
    Object.defineProperty(w.document, 'hidden', { configurable: true, value: true });
    const later = Date.now() + 11_000;
    w.Date.now = () => later;
    await w.activityTimer.fn();
    await w.activityTimer.fn();
    assert.deepEqual(bodies(), ['osc finished its turn', 'hooked finished its turn']);
  } finally {
    page.close();
  }
});

// Bug it catches (#4505 E11): zooming one split pane hid the other pane while state.splitIds still listed both,
// so activityPoll cleared the hidden pane's finished-turn .unread-pip.
test('split-pane zoom keeps unread pip on hidden pane until restored', async () => {
  const sessions = [
    { id: 's-z1', cli: 'claude', label: 'pane one', agentState: 'working', agentDoneAt: '' },
    { id: 's-z2', cli: 'codex', label: 'pane two', agentState: 'working', agentDoneAt: '' },
  ];
  let ticketSeq = 0;
  const page = await bootTerminalPage({
    width: 1280,
    setup: (w) => {
      captureActivityTimer(w);
      Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 800 });
      Object.defineProperty(w.document, 'hidden', { configurable: true, get: () => false });
      Object.defineProperty(w.document, 'visibilityState', { configurable: true, get: () => 'visible' });
      w.document.hasFocus = () => true;
    },
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: sessions.map(s => ({ ...s })), targets: [], foremen: [] });
      }
      if (url === '/api/terms?state=1') return jsonResp({ sessions: sessions.map(s => ({ ...s })) });
      if (url === '/api/terms/ticket') return jsonResp({ ticket: `t-${++ticketSeq}` });
      return jsonResp({});
    },
  });
  try {
    const { doc, w } = page;
    doc.querySelector('.sitem[data-session-id="s-z1"] .sitem-sel').click();
    await settle();
    doc.getElementById('btn-split').click();
    await settle();
    for (const s of page.sockets) s.open();
    await settle();
    doc.querySelector('.pane[data-session-id="s-z1"] .pane-act-zoom').click();
    await settle();
    assert.equal(doc.querySelector('.pane[data-session-id="s-z2"]').hidden, true);

    // Zoomed pane clears on poll; hidden pane must keep its unread pip.
    sessions[0] = { ...sessions[0], agentState: 'done', agentDoneAt: '2026-12-29T16:00:00Z' };
    sessions[1] = { ...sessions[1], agentState: 'done', agentDoneAt: '2026-12-29T16:00:01Z' };
    await w.activityTimer.fn();
    assert.equal(doc.querySelector('.sitem[data-session-id="s-z1"] .unread-pip'), null);
    assert.ok(doc.querySelector('.sitem[data-session-id="s-z2"] .unread-pip'));
    assert.ok(doc.querySelector('.gtab[data-session-id="s-z2"] .unread-pip'));

    // Restoring zoom makes pane 2 visible and clears its unread pip immediately.
    doc.querySelector('.pane[data-session-id="s-z1"] .pane-act-zoom').click();
    await settle();
    assert.equal(doc.querySelector('.sitem[data-session-id="s-z2"] .unread-pip'), null);
    assert.equal(doc.querySelector('.gtab[data-session-id="s-z2"] .unread-pip'), null);
  } finally {
    page.close();
  }
});

// Bug it catches (#4505 E7): phone rail poll refresh appended .sitem-note onto horizontal .sitem-sel rows.
test('phone rail rows omit .sitem-note across poll refreshes', async () => {
  const sessions = [{ id: 's-ph', cli: 'claude', label: 'phone-s', agentState: 'working', agentNote: 'Bash: ls' }];
  const page = await bootTerminalPage({
    width: 390,
    setup: captureActivityTimer,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: sessions.map(s => ({ ...s })), targets: [], foremen: [] });
      }
      if (url === '/api/terms?state=1') return jsonResp({ sessions: sessions.map(s => ({ ...s })) });
      return jsonResp({});
    },
  });
  try {
    const { doc, w } = page;
    sessions[0] = { ...sessions[0], agentState: 'waiting', agentDetail: 'permission', agentNote: 'Bash: git push' };
    await w.activityTimer.fn();
    const row = doc.querySelector('#srail-list .sitem[data-session-id="s-ph"]');
    assert.ok(row);
    assert.equal(row.querySelector('.sitem-note'), null);
    assert.equal(row.querySelector('.pane-pill'), null);
    assert.equal(row.querySelector('.unread-pip'), null);
  } finally {
    page.close();
  }
});

// Bug it catches (#4546 E1): handleWsMessage called ctx.actions.setEntryError, which /terminal's termUi
// ctx omits, throwing TypeError on an incoming error frame and leaving #banner-disc hidden.
test('incoming WebSocket error frame displays #banner-disc on /terminal without reconnecting', async () => {
  const sessions = [{ id: 's-err', cli: 'claude', label: 'err-s', cols: 135, rows: 45, attachedCount: 1 }];
  let ticketCalls = 0;
  const page = await bootTerminalPage({
    fetchHandler: (url, opts) => {
      if (url === '/api/terms' && (!opts.method || opts.method === 'GET')) {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket' && opts.method === 'POST') {
        ticketCalls += 1;
        return jsonResp({ ticket: `tok-err-${ticketCalls}` });
      }
      return jsonResp({});
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="s-err"]').click();
    await settle();
    await settle();
    assert.equal(sockets.length, 1);
    const ws = sockets[0];
    ws.open();
    ws.receive(JSON.stringify({ type: 'error', message: 'Could not read terminal window size.' }));
    await settle();
    assert.equal(doc.getElementById('banner-disc').hidden, false);
    assert.equal(doc.getElementById('banner-disc').className, 'tbanner bad');
    assert.match(doc.getElementById('banner-disc-text').textContent, /Could not read terminal window size\./);
    ws.close(1011, 'window-size-error');
    await settle();
    assert.equal(ticketCalls, 1);
    assert.equal(doc.getElementById('banner-disc').hidden, false);
  } finally {
    page.close();
  }
});

// Bug it catches (#4551): right-button mousedown/mouseup reached xterm.js on local and SSH panes,
// opening tmux's own menu alongside the page menu (and leaking on macOS Shift+Right-click).
test('right-button press and release are blocked on local and SSH panes while menu, Escape, and other mouse events work', async () => {
  const sessions = [
    { id: 's-loc', kind: 'shell-local', repo: 'api', label: 'local shell' },
    { id: 'host-ssh1', kind: 'shell-host', host: 'build-1', repo: 'api', label: 'ssh shell' },
  ];
  let ticketSeq = 0;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (url === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [] });
      }
      if (url === '/api/terms/ticket' && method === 'POST') {
        return jsonResp({ ticket: `tok-${++ticketSeq}`, expiresIn: 15 });
      }
      throw new Error(`unexpected fetch: ${method} ${url}`);
    },
  });
  try {
    const { w, doc, sockets } = page;
    const menu = doc.getElementById('term-ctx-menu');
    for (let i = 0; i < sessions.length; i += 1) {
      const sid = sessions[i].id;
      doc.querySelector(`#srail-list .sitem[data-session-id="${sid}"]`).click();
      await settle();
      await settle();
      sockets[i].open();
      sockets[i].sent.length = 0;

      const pane = doc.querySelector(`#pane-host .pane[data-session-id="${sid}"]`);
      const screen = doc.createElement('div');
      screen.className = 'xterm-screen';
      pane.querySelector('.gcanvas').appendChild(screen);
      const seen = [];
      for (const type of ['mousedown', 'mouseup', 'wheel']) {
        screen.addEventListener(type, (ev) => seen.push(`${type}:${ev.button ?? ''}`));
      }

      const rightDown = new w.MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 2 });
      const rightUp = new w.MouseEvent('mouseup', { bubbles: true, cancelable: true, button: 2 });
      screen.dispatchEvent(rightDown);
      screen.dispatchEvent(rightUp);
      assert.equal(rightDown.defaultPrevented, true, `${sid} right mousedown must be prevented`);
      assert.equal(rightUp.defaultPrevented, true, `${sid} right mouseup must be prevented`);
      assert.deepEqual(seen, [], `${sid} right press/release must not reach terminal`);
      assert.deepEqual(sockets[i].sent, [], `${sid} right press/release must send zero bytes`);

      const ctxEv = new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true });
      screen.dispatchEvent(ctxEv);
      assert.equal(ctxEv.defaultPrevented, true, `${sid} contextmenu must open page menu`);
      assert.equal(menu.hidden, false, `${sid} page menu must be visible`);

      w.document.activeElement.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
      assert.equal(menu.hidden, true, `${sid} Escape must close page menu`);

      // Dragging right-button release outside #pane-host must still be swallowed.
      const dragDown = new w.MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 2 });
      screen.dispatchEvent(dragDown);
      const outsideUp = new w.MouseEvent('mouseup', { bubbles: true, cancelable: true, button: 2 });
      doc.body.dispatchEvent(outsideUp);
      assert.equal(outsideUp.defaultPrevented, true, `${sid} dragged right mouseup must be swallowed`);

      // Shift+Right-click swallows mouse press/release (macOS leak guard) while leaving contextmenu open for browser.
      const shiftDown = new w.MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 2, shiftKey: true });
      const shiftUp = new w.MouseEvent('mouseup', { bubbles: true, cancelable: true, button: 2, shiftKey: true });
      const shiftCtx = new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true, shiftKey: true });
      screen.dispatchEvent(shiftDown);
      screen.dispatchEvent(shiftUp);
      screen.dispatchEvent(shiftCtx);
      assert.equal(shiftDown.defaultPrevented, true);
      assert.equal(shiftUp.defaultPrevented, true);
      assert.equal(shiftCtx.defaultPrevented, false);
      assert.equal(menu.hidden, true);
      assert.deepEqual(seen, [], `${sid} Shift+Right-click must not reach terminal`);

      // Left button, middle button, and wheel still pass through to terminal.
      screen.dispatchEvent(new w.MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 0 }));
      screen.dispatchEvent(new w.MouseEvent('mouseup', { bubbles: true, cancelable: true, button: 0 }));
      screen.dispatchEvent(new w.MouseEvent('mousedown', { bubbles: true, cancelable: true, button: 1 }));
      screen.dispatchEvent(new w.MouseEvent('mouseup', { bubbles: true, cancelable: true, button: 1 }));
      screen.dispatchEvent(new w.WheelEvent('wheel', { bubbles: true, cancelable: true, deltaY: 120 }));
      assert.deepEqual(seen, ['mousedown:0', 'mouseup:0', 'mousedown:1', 'mouseup:1', 'wheel:0']);
      assert.deepEqual(sockets[i].sent, [], `${sid} menu actions sent no stray bytes`);
    }
  } finally {
    page.close();
  }
});

// Bug it catches (#4590): collapsing one project in the session list must hide only its rows, keep state across
// refresh/reload and in memory when storage fails, show count and waiting/unread-done badges only while collapsed,
// leave the open session connected and accepting input, allow moving collapsed projects, and work on phone layout.
test('session rail collapses projects with count, waiting/done badges, persistence, and phone parity', async () => {
  const key = 'conveyor-terminal-collapsed-repos-1';
  const sessions = [
    { id: 's-p1-wait', kind: 'foreman', cli: 'claude', repo: 'alpha', label: 'alpha foreman', agentState: 'idle' },
    { id: 's-p1-done', kind: 'lane-research', cli: 'codex', repo: 'alpha', label: 'alpha research', agentState: 'idle' },
    { id: 's-p2-open', kind: 'shell-local', repo: 'beta', label: 'beta shell', agentState: 'idle' },
  ];
  let hidden = false;
  let focused = true;
  let ticketSeq = 0;
  let savedOrder = null;
  const makeFetch = () => (url, opts) => {
    const method = (opts && opts.method) || 'GET';
    if (url === '/api/terms' && method === 'GET') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: sessions.map((s) => ({ ...s })), targets: [], foremen: [] });
    }
    if (url === '/api/terms?state=1') return jsonResp({ sessions: sessions.map((s) => ({ ...s })) });
    if (url === '/api/terms/ticket') return jsonResp({ ticket: `tok-${++ticketSeq}` });
    if (url === '/api/terms/order' && method === 'POST') {
      savedOrder = JSON.parse(opts.body).order;
      return jsonResp({ order: savedOrder });
    }
    throw new Error(`unexpected fetch: ${method} ${url}`);
  };
  const setupCommon = (w, stored) => {
    captureActivityTimer(w);
    Object.defineProperty(w.document, 'hidden', { configurable: true, get: () => hidden });
    Object.defineProperty(w.document, 'visibilityState', { configurable: true, get: () => (hidden ? 'hidden' : 'visible') });
    w.document.hasFocus = () => focused;
    if (stored !== undefined) w.localStorage.setItem(key, stored);
  };
  const secOf = (doc, repo) => [...doc.querySelectorAll('.srail-sec')].find((el) => el.dataset.repo === repo);
  const toggleOf = (doc, repo) => secOf(doc, repo).querySelector('.srail-toggle');

  let persisted;
  const page = await bootTerminalPage({
    width: 1280,
    setup: (w) => setupCommon(w),
    fetchHandler: makeFetch(),
  });
  try {
    const { w, doc, sockets, adapters } = page;
    // Open both projects: no count and no notification badges on headings.
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-expanded'), 'true');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-arrow').textContent, '▾');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-count'), null);
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badges'), null);
    assert.equal(doc.querySelectorAll('#srail-list .sitem').length, 3);

    // Open a session in alpha so we verify collapsing does not drop or block it.
    doc.querySelector('.sitem[data-session-id="s-p1-wait"] .sitem-sel').click();
    await settle();
    sockets[0].open();
    sockets[0].sent.length = 0;

    // Collapse alpha: hides only alpha rows, beta stays visible, arrow turns right, count shows (2), focus stays on toggle.
    toggleOf(doc, 'alpha').focus();
    toggleOf(doc, 'alpha').click();
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-expanded'), 'false');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-arrow').textContent, '▸');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-name').textContent, 'alpha (2)');
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-label'), 'alpha, collapsed');
    assert.equal(doc.activeElement, toggleOf(doc, 'alpha'));
    assert.equal(secOf(doc, 'alpha').querySelectorAll('.sitem').length, 0);
    assert.equal(secOf(doc, 'beta').querySelectorAll('.sitem').length, 1);
    assert.equal(doc.querySelectorAll('#tab-list .gtab').length, 3);
    assert.equal(sockets[0].readyState, 1);

    // Active session in the collapsed project still accepts input.
    adapters[0].emitInput('ls\n');
    assert.ok(sockets[0].sent.length > 0, 'collapsed open session must still send input');

    // Collapsed project can still be moved with its grip handle via ArrowDown.
    secOf(doc, 'alpha').querySelector('.rail-grip').dispatchEvent(
      new w.KeyboardEvent('keydown', { key: 'ArrowDown', bubbles: true, cancelable: true }),
    );
    await settle();
    assert.deepEqual([...doc.querySelectorAll('.srail-sec')].map((el) => el.dataset.repo), ['beta', 'alpha']);
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-expanded'), 'false');
    assert.deepEqual(savedOrder, ['s-p2-open', 's-p1-wait', 's-p1-done']);

    // Trigger one waiting and one unread finished-turn session while alpha is collapsed.
    hidden = false;
    focused = false;
    sessions[0].agentState = 'waiting';
    await w.activityTimer.fn();
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-waiting').textContent, '1');
    assert.ok(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-waiting .dot-warn.dot-waiting'));
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-done'), null);
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-label'), 'alpha, collapsed, 1 waiting');

    sessions[1].agentState = 'done';
    sessions[1].agentDoneAt = '2026-12-30T14:00:00Z';
    await w.activityTimer.fn();
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-waiting').textContent, '1');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-done').textContent, '1');
    assert.ok(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-done .dot-done'));
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-label'), 'alpha, collapsed, 1 waiting, 1 finished');

    // Refresh via visibilitychange keeps alpha collapsed with both indicators.
    hidden = false;
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-expanded'), 'false');
    assert.equal(secOf(doc, 'alpha').querySelectorAll('.sitem').length, 0);
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-waiting').textContent, '1');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-done').textContent, '1');

    // Opening the done session from the tab bar does NOT expand alpha, and focusing it clears the lavender dot.
    doc.querySelector('.gtab[data-session-id="s-p1-done"] .gtab-sel').click();
    await settle();
    focused = true;
    w.dispatchEvent(new w.Event('focus'));
    await settle();
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-expanded'), 'false');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-done'), null);
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-waiting').textContent, '1');

    // Resolving the waiting session clears the amber dot.
    sessions[0].agentState = 'idle';
    await w.activityTimer.fn();
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badges'), null);
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-label'), 'alpha, collapsed');

    // Expanding alpha restores its rows and hides count/badges; wait/done on open project show neither on heading.
    sessions[0].agentState = 'waiting';
    await w.activityTimer.fn();
    toggleOf(doc, 'alpha').click();
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-expanded'), 'true');
    assert.equal(secOf(doc, 'alpha').querySelectorAll('.sitem').length, 2);
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-count'), null);
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badges'), null);

    // Collapse again and persist for reload check.
    toggleOf(doc, 'alpha').click();
    persisted = w.localStorage.getItem(key);
    assert.deepEqual(JSON.parse(persisted), ['alpha']);
  } finally {
    page.close();
  }

  // Reload keeps collapsed state from localStorage.
  const reloaded = await bootTerminalPage({
    width: 1280,
    setup: (w) => setupCommon(w, persisted),
    fetchHandler: makeFetch(),
  });
  try {
    assert.equal(toggleOf(reloaded.doc, 'alpha').getAttribute('aria-expanded'), 'false');
    assert.equal(secOf(reloaded.doc, 'alpha').querySelectorAll('.sitem').length, 0);
    assert.equal(secOf(reloaded.doc, 'beta').querySelectorAll('.sitem').length, 1);
  } finally {
    reloaded.close();
  }

  // Phone layout keeps the same arrow, collapsed state, and live badge refresh.
  sessions[0].agentState = 'idle';
  sessions[1].agentState = 'idle';
  sessions[1].agentDoneAt = '';
  const phone = await bootTerminalPage({
    width: 390,
    setup: (w) => setupCommon(w, persisted),
    fetchHandler: makeFetch(),
  });
  try {
    const { w, doc } = phone;
    doc.getElementById('term-switch').click();
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-expanded'), 'false');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-arrow').textContent, '▸');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-name').textContent, 'alpha (2)');
    assert.equal(secOf(doc, 'alpha').querySelectorAll('.sitem').length, 0);
    sessions[0].agentState = 'waiting';
    await w.activityTimer.fn();
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-badge.is-waiting').textContent, '1');
    toggleOf(doc, 'alpha').click();
    assert.equal(toggleOf(doc, 'alpha').getAttribute('aria-expanded'), 'true');
    assert.equal(toggleOf(doc, 'alpha').querySelector('.srail-arrow').textContent, '▾');
    assert.equal(secOf(doc, 'alpha').querySelectorAll('.sitem').length, 2);
  } finally {
    phone.close();
  }

  // When localStorage throws, collapse state still lasts in memory until the page closes.
  const noStore = await bootTerminalPage({
    width: 1280,
    setup: (w) => {
      setupCommon(w);
      Object.defineProperty(w, 'localStorage', {
        configurable: true,
        get() { throw new Error('storage blocked'); },
      });
    },
    fetchHandler: makeFetch(),
  });
  try {
    const { doc } = noStore;
    assert.equal(toggleOf(doc, 'beta').getAttribute('aria-expanded'), 'true');
    toggleOf(doc, 'beta').click();
    assert.equal(toggleOf(doc, 'beta').getAttribute('aria-expanded'), 'false');
    assert.equal(secOf(doc, 'beta').querySelectorAll('.sitem').length, 0);
  } finally {
    noStore.close();
  }
});

// Bug it catches (#4621): conveyor-term-open for a session missing from stale state.sessions cleared pendingSession
// without refreshing /api/terms, and left a non-unlock modal open instead of closing it before switching.
test('conveyor-term-open closes a non-unlock modal, refreshes stale sessions, and activates the new session', async () => {
  const sessions = [{ id: 's-1', kind: 'shell-local', repo: 'api', label: 'api shell' }];
  const targets = [{ kind: 'foreman', repo: 'api', label: 'api' }];
  const parentWin = { postMessage() {} };
  let termsGets = 0;
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?open=foreman&repo=api',
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        termsGets += 1;
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets });
      }
      if (target === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-stale' });
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
    setup: (w) => {
      Object.defineProperty(w, 'self', { configurable: true, value: {} });
      Object.defineProperty(w, 'parent', { configurable: true, value: parentWin });
    },
  });
  try {
    const { w, doc } = page;
    assert.equal(termsGets, 1);
    assert.equal(doc.getElementById('modal-new').hidden, false);

    // Session s-new started after initial /api/terms load, so state.sessions is stale.
    sessions.push({ id: 's-new', kind: 'shell-local', repo: 'api', label: 'new shell' });
    w.dispatchEvent(new w.MessageEvent('message', {
      data: { type: 'conveyor-term-open', session: 's-new' },
      origin: 'https://localhost:8443',
      source: parentWin,
    }));
    await settle();
    await settle();

    assert.equal(doc.getElementById('modal-new').hidden, true, 'non-unlock modal closes before switching');
    assert.equal(termsGets, 2, 'missing session triggers loadTerms() refresh');
    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="s-new"]').classList.contains('active'));
  } finally {
    page.close();
  }
});

// Bug it catches (#4621): maybeApplyPendingOpen discarded a host-* deep-link session during a transient hostError
// on initial /api/terms load, so the session never activated when the host recovered on the next clean load.
test('host-* ?session= deep-link survives transient hostError and activates on the next clean load', async () => {
  const local = { id: 'local-1', kind: 'shell-local', repo: 'api', label: 'api shell' };
  const remote = { id: 'host-abc', kind: 'shell-host', repo: 'api', label: 'host shell' };
  let hostDown = true;
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?session=host-abc',
    setup: captureActivityTimer,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp(hostDown
          ? { mode: 'local', enrolled: true, unlocked: true, sessions: [local], targets: [], hostError: 'Host timed out' }
          : { mode: 'local', enrolled: true, unlocked: true, sessions: [local, remote], targets: [], hostError: '' });
      }
      if (target === '/api/terms?state=1' && method === 'GET') {
        return jsonResp(hostDown
          ? { mode: 'local', enrolled: true, unlocked: true, sessions: [local], hostError: 'Host timed out' }
          : { mode: 'local', enrolled: true, unlocked: true, sessions: [local, remote], hostError: '' });
      }
      if (target === '/api/terms/ticket' && method === 'POST') return jsonResp({ ticket: 'tok-host' });
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  });
  try {
    const { w, doc } = page;
    assert.equal(doc.querySelector('#tab-list .gtab[data-session-id="host-abc"]'), null);
    assert.equal(doc.querySelector('#tab-list .gtab.active'), null);
    assert.match(doc.getElementById('term-notice').textContent, /Host timed out/);

    hostDown = false;
    await w.activityTimer.fn();
    await settle();
    await settle();

    assert.ok(doc.querySelector('#tab-list .gtab[data-session-id="host-abc"]').classList.contains('active'));
  } finally {
    page.close();
  }
});

// Bug it catches (#4621): #btn-empty-login hardcoded /login?next=%2Fterminal and dropped ?session=<sid>.
test('standalone #btn-empty-login preserves ?session= in ?next= without target="_top"', async () => {
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?session=ct-1',
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return new Response('Login required', { status: 401 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  });
  try {
    const { doc } = page;
    const link = doc.getElementById('btn-empty-login');
    assert.equal(link.hidden, false);
    assert.equal(link.getAttribute('href'), '/login?next=%2Fterminal%3Fsession%3Dct-1');
    assert.equal(link.getAttribute('target'), null);
  } finally {
    page.close();
  }
});

// Bug it catches (#4621): embedded #btn-empty-login lacked target="_top" and lost session=<sid> after the shell
// stripped consumed session/open params from the top window URL.
test('embedded #btn-empty-login uses target="_top" and keeps session=<sid> after shell consumes top URL params', async () => {
  const page = await bootTerminalPage({
    url: 'https://localhost:8443/terminal?session=ct-1',
    parentUrl: 'https://localhost:8443/?tab=terminal&foo=bar',
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return new Response('Login required', { status: 401 });
      }
      throw new Error(`unexpected fetch: ${method} ${target}`);
    },
  });
  try {
    const { doc } = page;
    const link = doc.getElementById('btn-empty-login');
    assert.equal(link.hidden, false);
    assert.equal(link.getAttribute('target'), '_top');
    assert.equal(link.getAttribute('href'), '/login?next=%2F%3Ftab%3Dterminal%26foo%3Dbar%26session%3Dct-1');
  } finally {
    page.close();
  }
});
