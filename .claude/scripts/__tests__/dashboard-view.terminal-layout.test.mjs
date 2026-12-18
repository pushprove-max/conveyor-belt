// SPDX-License-Identifier: Apache-2.0
// jsdom tests for /terminal 2-pane horizontal Split layout (>= 1100px) and phone rail sheet +
// sticky touch accessory bar (<= 700px) (#3714).
import assert from 'node:assert/strict';
import { cases, cssAt, read, settle } from './dashboard-view.helpers.mjs';
import { bootTerminalPage, jsonResp, setViewportWidth } from './dashboard-view.terminal-helpers.mjs';

const test = cases(import.meta.url);

function bootLayoutPage({ width = 1280, sessions = [], clipboard = null } = {}) {
  return bootTerminalPage({
    width,
    clipboard,
    fetchHandler: (target, opts) => {
      const method = (opts && opts.method) || 'GET';
      if (target === '/api/terms' && method === 'GET') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [...sessions], targets: [] });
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

function resizeWindow(w, width) {
  setViewportWidth(w, width);
  w.dispatchEvent(new w.Event('resize'));
}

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

    // Resize refits BOTH split adapters and sends resize frames to both WebSockets.
    const fit1Before = adapters[0].fitCalls;
    const fit2Before = adapters[1].fitCalls;
    const s1Before = sockets[0].sent.length;
    const s2Before = sockets[1].sent.length;
    resizeWindow(w, 1440);
    assert.equal(adapters[0].fitCalls, fit1Before + 1);
    assert.equal(adapters[1].fitCalls, fit2Before + 1);
    assert.deepEqual(JSON.parse(sockets[0].sent[s1Before]), { type: 'resize', cols: 120, rows: 36 });
    assert.deepEqual(JSON.parse(sockets[1].sent[s2Before]), { type: 'resize', cols: 120, rows: 36 });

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
    resizeWindow(w, 1024);
    assert.equal(shell.classList.contains('split-mode'), false);
    assert.equal(splitBtn.disabled, true);
    assert.equal(pane2.hidden, false);
    assert.equal(pane1.hidden, true);
    assert.equal(sockets[0].readyState, 1);
    assert.equal(sockets[1].readyState, 1);

    // Widening back >= 1100 px re-enables Split; toggling Split on then off restores single pane.
    resizeWindow(w, 1280);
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

    // Esc, Tab, and all four arrow keys emit standard ANSI bytes as userInput JSON frames.
    keyBtn('Esc').click();
    keyBtn('Tab').click();
    keyBtn('Up').click();
    keyBtn('Down').click();
    keyBtn('Left').click();
    keyBtn('Right').click();
    assert.deepEqual(sent().slice(start), [
      { type: 'userInput', data: '\x1b' },
      { type: 'userInput', data: '\t' },
      { type: 'userInput', data: '\x1b[A' },
      { type: 'userInput', data: '\x1b[B' },
      { type: 'userInput', data: '\x1b[D' },
      { type: 'userInput', data: '\x1b[C' },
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
    assert.deepEqual(sent().slice(start + 6), [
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

// Bug it catches (#3714, D2): touch Paste skipped multiline paste preview, leaked text on Cancel, or silently
// ignored clipboard read failures.
test('touch Paste opens multiline paste preview, cancels cleanly, sends via adapter.paste(), and reports denied clipboard', async () => {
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

    // Multiline clipboard opens preview modal; Cancel sends nothing.
    pasteBtn.click();
    await settle();
    assert.equal(doc.getElementById('modal-paste').hidden, false);
    assert.equal(doc.getElementById('paste-title').textContent, 'Send 3 lines to Foreman · api?');
    assert.equal(doc.getElementById('paste-preview').textContent, nextClip);
    doc.getElementById('paste-cancel').click();
    assert.equal(doc.getElementById('modal-paste').hidden, true);
    assert.equal(sockets[0].sent.length, sentBefore);

    // Confirming Send paste routes through adapter.paste() so bracketed paste applies.
    pasteBtn.click();
    await settle();
    doc.getElementById('paste-submit').click();
    assert.deepEqual(adapters[0].pasteCalls, [nextClip]);
    assert.deepEqual(JSON.parse(sockets[0].sent[sentBefore]), {
      type: 'userInput',
      data: `\x1b[200~${nextClip}\x1b[201~`,
    });

    // Single-line clipboard skips modal and pastes immediately.
    nextClip = 'ls -la';
    pasteBtn.click();
    await settle();
    assert.equal(doc.getElementById('modal-paste').hidden, true);
    assert.equal(adapters[0].pasteCalls.at(-1), 'ls -la');

    // Clipboard read failure shows a visible notice rather than swallowing silently.
    rejectClip = true;
    pasteBtn.click();
    await settle();
    assert.equal(doc.getElementById('term-notice').hidden, false);
    assert.match(doc.getElementById('term-notice').textContent, /Clipboard read is unavailable/);
  } finally {
    page.close();
  }
});

// Bug it catches (#3714 F1): switching to an already-connected tab left the prior tab's notice bar visible
// (external Foreman launch notice or touch Paste clipboard error) because activateSession stopped calling showNotice('').
test('switching to an already-connected tab clears prior external Foreman and clipboard error notices', async () => {
  const existing = { id: 's-shell', kind: 'shell-local', repo: 'web', label: 'web shell' };
  const foremen = [
    { repo: 'api', projects: ['api'], group: false, external: true, managed: false, sessionId: null },
  ];
  const created = { id: 's-ext', kind: 'foreman', cli: 'codex', repo: 'api', external: true, label: 'api foreman (codex)' };
  const clipboard = {
    readText: async () => { throw new Error('denied'); },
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
    const extTab = () => doc.querySelector('#tab-list .gtab[data-session-id="s-ext"]');
    const shellTab = () => doc.querySelector('#tab-list .gtab[data-session-id="s-shell"]');

    // Connect shell tab first so switching back later hits connectSession's early return.
    shellTab().click();
    await settle();
    await settle();
    sockets[0].open();
    assert.equal(notice.hidden, true);
    assert.equal(notice.textContent, '');

    // Launch external Foreman via New terminal modal -> stays connecting so EXTERNAL_NOTICE displays.
    doc.getElementById('btn-new').click();
    doc.getElementById('new-cli').value = 'codex';
    doc.getElementById('new-submit').click();
    await settle();
    await settle();
    assert.equal(notice.hidden, false);
    assert.match(notice.textContent, /Running in another terminal/);

    // Switch back to already-connected shell tab -> connectSession returns early, notice must clear.
    shellTab().click();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(notice.textContent, '');

    // Connect s-ext while s-shell stays active, then trigger clipboard error on s-shell.
    sockets[1].open();
    doc.querySelector('.touch-key[data-touch-key="Paste"]').click();
    await settle();
    assert.equal(notice.hidden, false);
    assert.match(notice.textContent, /Clipboard read is unavailable/);

    // Switch to already-connected Foreman tab -> notice must clear (b3ca69ffa: external notice does not stick).
    extTab().click();
    await settle();
    assert.equal(notice.hidden, true);
    assert.equal(notice.textContent, '');
    assert.equal(sockets.length, 2, 'switching between already-connected tabs must not open new sockets');
  } finally {
    page.close();
  }
});

// Stylesheet media-rule check: jsdom performs no layout, so assert the CSS breakpoints directly.
// Bug it catches (#3714, F2): wrong media thresholds hid Split at 1100px, exposed Split at 1099px, showed the
// rail or rail button on tablets (701-820px), or left the rail button or touch bar hidden at 700px.
test('terminal.css hides Split below 1100px, hides rail and rail button on tablets (701-820px), and activates phone rail button, sheet rail, and touch bar at <= 700px', () => {
  const sheet = read('terminal.css');
  const html = read('terminal.html');
  const wide = cssAt(1100, sheet);
  const mid = cssAt(1099, sheet);
  const tabletWide = cssAt(821, sheet);
  const tablet = cssAt(768, sheet);
  const phone = cssAt(700, sheet);
  const abovePhone = cssAt(701, sheet);

  const btnRailTag = html.match(/<button[^>]*id="btn-rail"[^>]*>/)?.[0] || '';
  assert.match(btnRailTag, /\bclass="[^"]*\bhide-phone\b[^"]*"/);
  assert.doesNotMatch(wide, /\.btn-split\s*\{\s*display:\s*none;/);
  assert.match(mid, /\.btn-split\s*\{\s*display:\s*none;/);
  assert.match(wide, /\.shell-app\.split-mode\s+\.srail\s*\{\s*display:\s*none;/);
  assert.match(tablet, /\.srail,\s*\.hide-phone\s*\{\s*display:\s*none;/);
  assert.match(abovePhone, /\.srail,\s*\.hide-phone\s*\{\s*display:\s*none;/);
  assert.match(cssAt(820, sheet), /\.srail,\s*\.hide-phone\s*\{\s*display:\s*none;/);
  assert.doesNotMatch(tabletWide, /\.srail,\s*\.hide-phone\s*\{\s*display:\s*none;/);
  assert.doesNotMatch(abovePhone, /\.btn-rail\s*\{\s*display:\s*inline-flex;/);
  assert.doesNotMatch(tablet, /\.btn-rail\s*\{\s*display:\s*inline-flex;/);
  assert.doesNotMatch(cssAt(820, sheet), /\.btn-rail\s*\{\s*display:\s*inline-flex;/);
  const hideIdx = phone.search(/\.srail,\s*\.hide-phone\s*\{\s*display:\s*none;/);
  const showBtnIdx = phone.search(/\.btn-rail\s*\{\s*display:\s*inline-flex;/);
  assert.ok(hideIdx >= 0 && showBtnIdx > hideIdx, 'phone rule must re-show .btn-rail after .hide-phone');
  assert.match(phone, /\.touch-bar\s*\{[^}]*display:\s*flex;/);
  assert.match(phone, /\.shell-app\.rail-sheet-open\s+\.srail\s*\{\s*display:\s*flex;/);
  assert.doesNotMatch(abovePhone, /\.touch-bar\s*\{[^}]*display:\s*flex;/);
});
