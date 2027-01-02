// SPDX-License-Identifier: Apache-2.0
// jsdom tests for the live Chat transcript overlay, [Chat | Terminal] toggles, Cmd/Ctrl+Shift+J,
// mobile passive attach, cursor polling, safe-DOM Markdown/diffs/diagrams, and inline images/lightbox.
import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { bootTerminalPage, jsonResp, installFakeTimers, loadLinksHelper, makeChatRouter } from './dashboard-view.terminal-helpers.mjs';
import { cssAt, makeFakeVisualViewport, settle } from './dashboard-view.helpers.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const DASH = path.join(HERE, '..', '..', 'dashboard');
const readDash = (rel) => fs.readFileSync(path.join(DASH, rel), 'utf8');

function userWheelUp(w, stream, deltaY = -100) {
  const ev = new w.Event('wheel', { bubbles: true, cancelable: true });
  ev.deltaY = deltaY;
  ev.deltaX = 0;
  stream.dispatchEvent(ev);
}

function userTouchMove(w, stream, fromY, toY, fromX = 100, toX = 100) {
  const ts = new w.Event('touchstart', { bubbles: true, cancelable: true });
  ts.touches = [{ clientX: fromX, clientY: fromY }];
  stream.dispatchEvent(ts);
  const tm = new w.Event('touchmove', { bubbles: true, cancelable: true });
  tm.touches = [{ clientX: toX, clientY: toY }];
  stream.dispatchEvent(tm);
  stream.dispatchEvent(new w.Event('touchend', { bubbles: true, cancelable: true }));
}

function assertAttachIcon(btn, label) {
  assert.equal(btn.textContent, '', 'Attach shows no text');
  assert.equal(btn.children.length, 1);
  assert.ok(btn.querySelector('svg.chat-attach-icon path[d^="M14.3"]'), 'Attach shows the paper clip');
  assert.equal(btn.getAttribute('aria-label'), label);
  assert.equal(btn.title, label);
}

function sessionRow(overrides = {}) {
  return {
    id: 'ct-001',
    kind: 'lane-fast',
    repo: 'demo-repo',
    label: 'demo-repo (claude)',
    cli: 'claude',
    owner: 'owner',
    attachedCount: 1,
    cols: 120,
    rows: 36,
    dead: false,
    chatSupported: true,
    agentState: 'idle',
    ...overrides,
  };
}

// Bug it catches (#4514 slice 1): toggle leaked onto plain shells, hid on eligible CLIs/Foreman,
// failed to toggle per pane in Split, or dropped the WebSocket/adapter across Cmd/Ctrl+Shift+J.
test('toggle visibility by session eligibility, Split independence, Cmd/Ctrl+Shift+J, and reload persistence', async () => {
  const sessions = [
    sessionRow({ id: 'ct-claude', cli: 'claude', label: 'claude-s', chatSupported: true }),
    sessionRow({ id: 'ct-codex', cli: 'codex', label: 'codex-s', chatSupported: true }),
    sessionRow({ id: 'ct-open', cli: 'opencode', label: 'opencode-s', chatSupported: true }),
    sessionRow({ id: 'ct-agy', cli: 'antigravity', label: 'agy-s', chatSupported: true }),
    sessionRow({ id: 'ct-fm', kind: 'foreman', cli: 'codex', label: 'foreman-s', chatSupported: true }),
    sessionRow({ id: 'ct-sh', kind: 'shell-local', cli: 'shell-local', label: 'plain shell', chatSupported: false }),
  ];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({ sessions, chatReplies: [{ cursor: 'c1', reset: false, events: [] }] }),
    setup: loadLinksHelper,
  });
  try {
    const { w, doc, sockets, adapters } = page;
    const toggle = doc.getElementById('view-toggle');
    for (const sid of ['ct-claude', 'ct-codex', 'ct-open', 'ct-agy', 'ct-fm']) {
      doc.querySelector(`#srail-list .sitem[data-session-id="${sid}"]`).click();
      await settle();
      await settle();
      assert.equal(toggle.hidden, false, `eligible session ${sid} must show desktop Chat toggle`);
    }
    doc.querySelector('#srail-list .sitem[data-session-id="ct-sh"]').click();
    await settle();
    assert.equal(toggle.hidden, true, 'plain shell must hide desktop Chat toggle');

    // Back to Claude, toggle via Ctrl+Shift+J on Linux and verify WS + adapter stay mounted.
    Object.defineProperty(w.navigator, 'platform', { configurable: true, value: 'Linux x86_64' });
    doc.querySelector('#srail-list .sitem[data-session-id="ct-claude"]').click();
    await settle();
    await settle();
    const wsBefore = sockets[0];
    const adapterBefore = adapters[0];
    const closedBefore = wsBefore.closed;
    w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'J', ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true }));
    await settle();
    assert.equal(doc.querySelector('.pane[data-session-id="ct-claude"]').classList.contains('is-chat-open'), true);
    assert.equal(sockets[0], wsBefore);
    assert.equal(wsBefore.closed, closedBefore, 'WebSocket must not close on Chat toggle');
    assert.equal(adapterBefore.disposed, false, 'adapter must not dispose on Chat toggle');
    assert.deepEqual(adapterBefore.surfaceHiddenCalls.at(-1), true, 'WebGL surface parks on Chat open');
    assert.equal(w.localStorage.getItem('conveyor-terminal-prefs-1'), null, 'Ctrl+Shift+J must not persist a default view');

    // Split mode exposes per-pane toggles and lets pane 1 stay Chat while pane 2 stays Terminal.
    doc.getElementById('btn-split').click();
    await settle();
    await settle();
    assert.equal(toggle.hidden, true, 'toolbar toggle hides in Split mode');
    const pane1 = doc.querySelector('.pane[data-session-id="ct-claude"]');
    const pane2 = doc.querySelector('.pane[data-session-id="ct-codex"]');
    assert.equal(pane1.querySelector('.pane-view-toggle').hidden, false);
    assert.equal(pane2.querySelector('.pane-view-toggle').hidden, false);
    pane2.querySelector('.pane-view-toggle button[data-view-mode="terminal"]').click();
    await settle();
    assert.equal(pane1.classList.contains('is-chat-open'), true);
    assert.equal(pane2.classList.contains('is-chat-open'), false);
    assert.equal(w.localStorage.getItem('conveyor-terminal-prefs-1'), null, 'pane toggle must not persist a default view');
  } finally {
    page.close();
  }

  // Reload with persisted viewMode: 'chat' restores Chat automatically, including Board-embedded desktop.
  const reloaded = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({ sessions: [sessions[0]], chatReplies: [{ cursor: 'c1', reset: false, events: [] }] }),
    setup: (w) => {
      loadLinksHelper(w);
      Object.defineProperty(w, 'self', { configurable: true, value: {} });
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    assert.equal(reloaded.doc.getElementById('term-shell').classList.contains('embedded'), true);
    reloaded.doc.querySelector('#srail-list .sitem[data-session-id="ct-claude"]').click();
    await settle();
    await settle();
    assert.equal(reloaded.doc.getElementById('view-toggle').hidden, false, 'embedded desktop shows Chat toggle');
    assert.equal(reloaded.doc.querySelector('.pane[data-session-id="ct-claude"]').classList.contains('is-chat-open'), true);
    // Bug E7: mounting in persisted Chat mode must pass surfaceHidden so WebGL is never allocated then disposed.
    assert.equal(reloaded.adapters[0].mountOpts.surfaceHidden, true, 'persisted Chat mounts with surfaceHidden: true');
  } finally {
    reloaded.close();
  }
});

// Bug it catches (#4514 slice 1): mobile Chat opened non-passively with Fit sizing and 0 viewers,
// shrinking shared desktop tmux dimensions.
test('mobile 390px Chat shows compact toggle, hides touch bar, and attaches passively with ?passive=1', async () => {
  const session = sessionRow({ id: 'ct-mob', attachedCount: 0, cols: 120, rows: 36, chatSupported: true });
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeChatRouter({ sessions: [session], chatReplies: [{ cursor: 'c1', reset: false, events: [] }] }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ mobileSizing: 'fit', viewMode: 'chat' }));
    },
  });
  try {
    const { doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-mob"]').click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('mobile-view-toggle').hidden, false);
    assert.equal(doc.getElementById('view-toggle').hidden, true);
    assert.equal(doc.getElementById('term-shell').classList.contains('active-chat-open'), true);
    // Bug E4: passive wide-pan strip and .is-wide stay hidden in mobile Chat, and CSS hides .mod-strip.
    assert.equal(doc.getElementById('wide-strip').hidden, true, 'wide-strip must stay hidden above mobile Chat');
    assert.equal(doc.querySelector('.pane[data-session-id="ct-mob"]').classList.contains('is-wide'), false);
    assert.match(readDash('terminal.css'), /\.shell-app\.active-chat-open\s+\.mod-strip\s*\{[^}]*display:\s*none/);
    assert.doesNotMatch(readDash('terminal.css'), /\.touch-mod-strip/);
    assert.ok(sockets.length >= 1);
    assert.match(sockets[0].url, /\?passive=1$/, 'mobile Chat must attach passively even under Fit sizing');
    const resizeMsgs = sockets[0].sent.filter((m) => typeof m === 'string' && m.includes('"type":"resize"'));
    assert.equal(resizeMsgs.length, 0, 'mobile Chat must not send resize frames');
  } finally {
    page.close();
  }
});

// Bug it catches (#4514 slice 1): cursor polling ran while hidden, used wrong idle/working cadence,
// failed to refresh immediately on visibility return, or failed to replace on reset: true.
test('visible Chat polls by cursor (1.5s working / 5s idle), pauses when hidden, refreshes on return, and merges/resets', async () => {
  const session = sessionRow({ id: 'ct-poll', agentState: 'working', chatSupported: true });
  const replies = [
    { cursor: 'c1', reset: false, events: [{ id: 't1', kind: 'tool', rev: 1, tool: 'read_file', stepKind: 'read', label: 'Read a.js', input: { Path: 'a.js' }, status: 'pending' }] },
    // Bug E2: incremental rev-2 tool completion omits tool/input (matching _merge_tool_event); merge must preserve rev-1 metadata.
    { cursor: 'c2', reset: false, events: [{ id: 't1', kind: 'tool', rev: 2, tool: '', input: null, output: 'ok', status: 'ok' }] },
    { cursor: 'c3', reset: true, events: [{ id: 'm1', kind: 'assistant', rev: 1, text: 'reset transcript' }] },
  ];
  let timers;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({ sessions: [session], chatReplies: replies }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc, calls } = page;
    const chatCalls = () => calls.filter((c) => String(c.url).includes('/chat?'));
    doc.querySelector('#srail-list .sitem[data-session-id="ct-poll"]').click();
    await settle();
    await settle();
    assert.match(chatCalls()[0].url, /\/api\/terms\/ct-poll\/chat\?tail=1$/);
    const workingTimer = timers.timers.find((t) => !t.cleared && !t.ran && t.ms === 1500);
    assert.ok(workingTimer, 'working session must schedule ~1.5s poll');

    // Fire 1.5s poll -> sends cursor=c1, merges rev 2 over rev 1.
    workingTimer.ran = true;
    workingTimer.fn();
    await settle();
    await settle();
    assert.match(chatCalls()[1].url, /cursor=c1$/);
    assert.equal(doc.querySelectorAll('.chat-step.is-now').length, 0, 'completed call leaves active row');
    assert.equal(doc.querySelector('.chat-step .chat-step-label').textContent, 'Read a.js', 'rev-2 merge must keep rev-1 tool name and target');
    assert.match(doc.querySelector('details.chat-tools summary').textContent, /Read 1 file/, 'rev-2 merge must keep summary category');

    // Switch session idle -> schedules 5s poll (programStatus idle on connected socket).
    session.agentState = 'idle';
    page.sockets[0].open();
    page.adapters[0].emitProgramStatus({ state: 'idle', label: 'done' });
    Object.defineProperty(w.document, 'hidden', { configurable: true, value: true });
    Object.defineProperty(w.document, 'visibilityState', { configurable: true, value: 'hidden' });
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    const countWhileHidden = chatCalls().length;
    timers.flush(10000);
    await settle();
    assert.equal(chatCalls().length, countWhileHidden, 'hidden tab must not poll');

    // Visibility return refreshes immediately and handles reset: true replacement.
    Object.defineProperty(w.document, 'hidden', { configurable: true, value: false });
    Object.defineProperty(w.document, 'visibilityState', { configurable: true, value: 'visible' });
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    await settle();
    assert.equal(chatCalls().length, countWhileHidden + 1, 'visibility return triggers immediate refresh');
    assert.match(doc.querySelector('.chat-stream').textContent, /reset transcript/);
    assert.equal(doc.querySelectorAll('.chat-tool-item').length, 0, 'reset: true replaces previous events');
    assert.ok(timers.timers.some((t) => !t.cleared && !t.ran && t.ms === 5000), 'idle session must schedule ~5s poll');
  } finally {
    page.close();
  }
});

// Bug it catches (#4514 slice 1): XSS via HTML tags, unsafe javascript:/data: links, broken table scroll,
// missing Copy code, unlinked path:line, unisolated Mermaid/termaid, or ungrouped/uncolored tool diffs.
test('Chat renders safe DOM Markdown, tables, Copy code, links, isolated diagrams, thinking/tool diffs, images, and lightbox', async () => {
  const copied = [];
  const events = [
    {
      id: 'u1',
      kind: 'user',
      rev: 1,
      text: "Check '/tmp/conveyor-term-uploads/ct-md/my shot.png'",
    },
    { id: 'th1', kind: 'thinking', rev: 1, durationSec: 5, text: 'Comparing transcript formats\nline two' },
    { id: 'tl1', kind: 'tool', rev: 1, tool: 'read_file', stepKind: 'read', label: 'Read a.js', input: { Path: 'src/a.js' }, status: 'ok' },
    { id: 'tl2', kind: 'tool', rev: 1, tool: 'read_file', stepKind: 'read', label: 'Read b.js', input: { Path: 'src/b.js' }, status: 'ok' },
    {
      id: 'tl3',
      kind: 'tool',
      rev: 1,
      tool: 'edit_file',
      stepKind: 'edit',
      label: 'Edited a.js',
      input: { Path: 'src/a.js', Target: 'oldLine()', Replacement: 'newLine()\nextraLine()' },
      status: 'ok',
    },
    // Bug E5: Codex apply_patch (raw string) and Claude MultiEdit (lowercase edits) must produce diffs and counts.
    {
      id: 'tl3b',
      kind: 'tool',
      rev: 1,
      tool: 'apply_patch',
      stepKind: 'edit',
      label: 'Edited p.js',
      input: '*** Begin Patch\n*** Update File: src/p.js\n@@\n-before\n+after1\n+after2\n*** End Patch',
      status: 'ok',
    },
    {
      id: 'tl3c',
      kind: 'tool',
      rev: 1,
      tool: 'MultiEdit',
      stepKind: 'edit',
      label: 'Edited m.js',
      input: { file_path: 'src/m.js', edits: [{ old_string: 'x', new_string: 'y' }, { old_string: 'p\nq', new_string: 'r' }] },
      status: 'ok',
    },
    { id: 'tl4', kind: 'tool', rev: 1, tool: 'run_command', stepKind: 'run', label: 'npm test', input: { CommandLine: 'npm test' }, output: 'ok', status: 'ok' },
    {
      id: 'a1',
      kind: 'assistant',
      rev: 1,
      text: [
        '## Summary',
        'Literal HTML <script>alert(1)</script> and <img src=x onerror=alert(1)> stay text.',
        'Links: [ok](https://example.com/docs) and [bad](javascript:alert(1)) and [data](data:text/html,hi) and src/a.js:42.',
        // Bug E6: link labels containing file paths, inline-code paths, URLs, or image paths must not nest <a> or <button>.
        'Nested: [src/a.js:42](src/a.js:42) and [`src/a.js:42`](src/a.js:42) and [https://example.com](https://example.com) and [docs/reconnect-bench.svg](https://example.com).',
        '',
        '- [x] Checked',
        '- [ ] Pending',
        '',
        '| CLI | Source |',
        '| --- | --- |',
        '| Claude | jsonl |',
        '',
        '```javascript',
        'console.log("hi");',
        '```',
        '',
        '```diff',
        '@@ -1,1 +1,1 @@',
        '-old',
        '+new',
        '```',
        '',
        '```mermaid',
        'graph LR; A-->B;',
        '```',
        '',
        '```termaid',
        'flowchart TD; X-->Y;',
        '```',
        '',
        '![Chart](docs/reconnect-bench.svg)',
      ].join('\n'),
    },
  ];
  const session = sessionRow({ id: 'ct-md', chatSupported: true });
  const page = await bootTerminalPage({
    width: 1280,
    clipboard: { writeText: async (t) => { copied.push(t); } },
    fetchHandler: makeChatRouter({ sessions: [session], chatReplies: [{ cursor: 'c1', reset: false, events }] }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-md"]').click();
    await settle();
    await settle();

    const stream = doc.querySelector('.chat-stream');
    // Safe DOM: no injected script or broken onerror img element.
    assert.equal(stream.querySelectorAll('script').length, 0);
    assert.equal(stream.querySelectorAll('img[onerror]').length, 0);
    assert.match(stream.textContent, /<script>alert\(1\)<\/script>/);

    // Links: http(s) safe, javascript:/data: NOT rendered as <a>, path:line opens file viewer.
    const links = [...stream.querySelectorAll('a')];
    assert.ok(links.some((a) => a.href === 'https://example.com/docs' && a.rel === 'noopener noreferrer'));
    assert.ok(!links.some((a) => /^javascript:|^data:/i.test(a.getAttribute('href') || '')));
    const fileLink = links.find((a) => a.textContent === 'src/a.js:42');
    assert.ok(fileLink);
    assert.equal(fileLink.getAttribute('href'), '/api/terms/ct-md/file?path=src%2Fa.js&line=42#L42');
    assert.equal(stream.querySelectorAll('a a').length, 0, 'Markdown links must not nest <a> elements');
    assert.equal(stream.querySelectorAll('a button').length, 0, 'Markdown links must not nest <button> elements');

    // GFM table inside scroll wrapper.
    assert.ok(stream.querySelector('.chat-table-wrap > table.chat-table'));

    // Language-tagged fence + Copy code + colored diff fence.
    const jsFence = stream.querySelector('.chat-code[data-lang="javascript"]');
    assert.ok(jsFence);
    const copyBtn = jsFence.querySelector('.chat-copy-btn');
    copyBtn.click();
    await settle();
    assert.deepEqual(copied, ['console.log("hi");']);
    assert.equal(copyBtn.textContent, 'Copied');
    assert.ok(stream.querySelector('.chat-code[data-lang="diff"] .chat-diff-add'));
    assert.ok(stream.querySelector('.chat-code[data-lang="diff"] .chat-diff-del'));

    // Mermaid and termaid diagram blocks: no Isolated badge, Source toggle present.
    const merBlock = stream.querySelector('.chat-diagram[data-diagram="mermaid"]');
    const terBlock = stream.querySelector('.chat-diagram[data-diagram="termaid"]');
    assert.ok(merBlock, 'mermaid diagram block must render');
    assert.ok(terBlock, 'termaid diagram block must render');
    assert.equal(merBlock.querySelector('.chat-diagram-badge'), null, 'Isolated badge must be removed');
    assert.ok(merBlock.querySelector('.chat-source-btn'), 'mermaid block must have Source toggle');
    assert.ok(terBlock.querySelector('.chat-source-btn'), 'termaid block must have Source toggle');

    // Single folded run combines thoughts with text and tools; diff steps show +6 / -5 counts.
    const toolFold = stream.querySelector('details.chat-tools');
    assert.match(toolFold.querySelector('summary').textContent, /Read 2 files, edited 3 files, ran 1 command, thought once/);
    assert.equal(toolFold.querySelectorAll('.chat-step').length, 7, '6 tool calls + 1 non-empty thought in one run');
    assert.match(toolFold.querySelector('.chat-thinking-text').textContent, /Comparing transcript formats/);
    let totalAdd = 0;
    let totalDel = 0;
    for (const el of toolFold.querySelectorAll('.chat-step-meta .chat-diff-add')) totalAdd += Number(el.textContent.slice(1));
    for (const el of toolFold.querySelectorAll('.chat-step-meta .chat-diff-del')) totalDel += Number(el.textContent.slice(1));
    assert.equal(totalAdd, 6);
    assert.equal(totalDel, 5);
    assert.equal(toolFold.querySelectorAll('.chat-diff').length, 3, 'edit_file, apply_patch, and MultiEdit all render diffs');

    // Inline uploaded image thumbnail in user bubble + agent-referenced image card.
    const thumb = stream.querySelector('.chat-ububble .chat-thumb');
    assert.ok(thumb);
    assert.equal(
      thumb.querySelector('img').getAttribute('src'),
      '/api/terms/ct-md/file?path=%2Ftmp%2Fconveyor-term-uploads%2Fct-md%2Fmy%20shot.png',
    );
    const card = stream.querySelector('.chat-abubble .chat-img-card');
    assert.ok(card);
    assert.equal(
      card.querySelector('img').getAttribute('src'),
      '/api/terms/ct-md/file?path=docs%2Freconnect-bench.svg',
    );

    // Lightbox open and dismissal via Close, backdrop, and Escape.
    const lb = doc.getElementById('chat-lightbox');
    thumb.click();
    assert.equal(lb.hidden, false);
    assert.equal(doc.getElementById('chat-lightbox-img').getAttribute('src'), thumb.querySelector('img').getAttribute('src'));
    doc.getElementById('chat-lightbox-close').click();
    assert.equal(lb.hidden, true);
    card.click();
    assert.equal(lb.hidden, false);
    lb.dispatchEvent(new w.MouseEvent('click', { bubbles: true }));
    assert.equal(lb.hidden, true);
    card.click();
    assert.equal(lb.hidden, false);
    w.document.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(lb.hidden, true);

    // Bug E3: Copy code must report 'Copy failed' when clipboard rejects or is unavailable.
    Object.defineProperty(w.navigator, 'clipboard', {
      configurable: true,
      value: { writeText: async () => { throw new Error('denied'); } },
    });
    copyBtn.disabled = false;
    copyBtn.click();
    await settle();
    await settle();
    assert.equal(copyBtn.textContent, 'Copy failed', 'rejected clipboard write must not report Copied');
    Object.defineProperty(w.navigator, 'clipboard', { configurable: true, value: undefined });
    copyBtn.click();
    await settle();
    await settle();
    assert.equal(copyBtn.textContent, 'Copy failed', 'missing clipboard must not report Copied');
  } finally {
    page.close();
  }
});

function makeInteractiveChatRouter({ sessions, chatReplies = [], onSend, onStop, onUpload }) {
  let chatIdx = 0;
  return (url, opts) => {
    const sUrl = String(url);
    if (sUrl === '/api/terms') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
    }
    if (sUrl === '/api/terms/ticket' && opts?.method === 'POST') {
      return jsonResp({ ticket: 'tk-1' });
    }
    if (sUrl.includes('/chat/send') && opts?.method === 'POST') {
      const body = opts.body ? JSON.parse(opts.body) : {};
      return onSend ? onSend(sUrl, body) : jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' });
    }
    if (sUrl.includes('/chat/stop') && opts?.method === 'POST') {
      const body = opts.body ? JSON.parse(opts.body) : {};
      return onStop ? onStop(sUrl, body) : jsonResp({ ok: true, key: 'Escape', paneId: '%1' });
    }
    if (sUrl.endsWith('/upload') && opts?.method === 'POST') {
      return onUpload ? onUpload(sUrl, opts) : jsonResp({ path: `/tmp/conveyor-term-uploads/ct-1/${decodeURIComponent(opts.headers['X-File-Name'])}` });
    }
    if (sUrl.includes('/chat?')) {
      const reply = chatReplies[Math.min(chatIdx, chatReplies.length - 1)] || { source: 'claude', paneId: '%1', cursor: 'c1', reset: false, events: [] };
      chatIdx += 1;
      return typeof reply === 'function' ? reply(sUrl) : jsonResp(reply);
    }
    return jsonResp({}, 404);
  };
}

// Bug it catches (#4514 slice 2): Enter sent during IME composition, Shift+Enter sent instead of
// inserting newline, mobile Chat left the 7x2 touch bar visible, or typing/pasting in the composer
// leaked into xterm behind the Chat cover.
test('composer IME/Shift+Enter/Enter rules, 390px mobile touch bar hiding, and paste/focus isolation', async () => {
  const sent = [];
  const sessions = [sessionRow({ id: 'ct-comp', cli: 'claude', label: 'foreman (claude)', agentState: 'idle' })];
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%7', cursor: 'c1', reset: false, events: [{ id: 'u1', kind: 'user', text: 'hi' }] }],
      onSend: (url, body) => {
        sent.push({ url, body });
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%7' });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-comp"]').click();
    await settle();
    await settle();

    const shell = doc.getElementById('term-shell');
    const input = doc.querySelector('.chat-input');
    assert.ok(input, 'composer box must render in Chat mode');
    assert.equal(input.tagName, 'DIV', 'composer must not be a textarea form field (#4662 D1)');
    assert.equal(doc.querySelector('.pane-chat textarea'), null, 'Chat must hold no textarea (#4662 D1)');
    assert.equal(shell.classList.contains('active-chat-open'), true, 'mobile Chat hides terminal touch bar');
    assert.equal(input.getAttribute('contenteditable'), 'plaintext-only', 'mobile Chat uses plaintext-only editable div');
    assert.equal(input.getAttribute('role'), 'textbox');
    assert.equal(input.getAttribute('aria-multiline'), 'true');
    assert.equal(input.getAttribute('aria-label'), 'Chat message');
    assert.equal(input.getAttribute('inputmode'), null, 'mobile Chat must not suppress OS keyboard');
    // Form-field opt-out attributes were removed with the textarea (#4662); spelling/autocorrect stay on.
    for (const k of ['autocomplete', 'data-1p-ignore', 'data-lpignore', 'data-bwignore', 'data-form-type', 'name', 'id']) {
      assert.equal(input.getAttribute(k), null, `.chat-input ${k}`);
    }
    assert.notEqual(input.getAttribute('autocorrect'), 'off');
    assert.notEqual(input.getAttribute('autocapitalize'), 'off');
    assert.notEqual(input.getAttribute('spellcheck'), 'false');
    // Catches a render that puts text back over the paper clip, and a phone button smaller than 44 px.
    const attachBtn = doc.querySelector('.chat-attach-btn');
    assertAttachIcon(attachBtn, 'Attach a photo or file');
    input.value = 'draft';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assertAttachIcon(attachBtn, 'Attach a photo or file');
    let picked = 0;
    doc.querySelector('.chat-attach-input').click = () => { picked += 1; };
    attachBtn.click();
    assert.equal(picked, 1, 'a tap on the paper clip opens the chat file picker');
    // jsdom does not evaluate media queries, so cssAt applies the 390px rules.
    const style = doc.createElement('style');
    style.textContent = cssAt(390, readDash('terminal-mobility.css'));
    doc.head.append(style);
    assert.equal(w.getComputedStyle(attachBtn).minHeight, '44px');
    assert.equal(w.getComputedStyle(attachBtn).minWidth, '44px');
    style.remove();
    assert.equal(doc.querySelector('.chat-passive-note').hidden, true, 'passive PTY note stays hidden in Chat mode on 390px');

    // Multiline text paste inside composer must NOT paste into xterm.
    const pastesBefore = adapters[0].pasteCalls.length;
    const textPaste = new w.Event('paste', { bubbles: true, cancelable: true });
    textPaste.clipboardData = { files: [], items: [], getData: (t) => (t === 'text/plain' ? 'line1\nline2' : '') };
    input.dispatchEvent(textPaste);
    assert.equal(textPaste.defaultPrevented, false, 'plain text paste stays native in composer');
    assert.equal(adapters[0].pasteCalls.length, pastesBefore, 'composer paste must not leak to terminal');

    // IME isComposing and legacy keyCode 229 must not submit.
    input.value = '日本語';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    input.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', isComposing: true, bubbles: true, cancelable: true }));
    const ev229 = new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true });
    Object.defineProperty(ev229, 'keyCode', { value: 229 });
    input.dispatchEvent(ev229);
    await settle();
    assert.equal(sent.length, 0, 'IME composition Enter must not send');

    // Shift+Enter must not submit.
    const shiftEnter = new w.KeyboardEvent('keydown', { key: 'Enter', shiftKey: true, bubbles: true, cancelable: true });
    input.dispatchEvent(shiftEnter);
    await settle();
    assert.equal(shiftEnter.defaultPrevented, false, 'Shift+Enter keeps native newline');
    assert.equal(sent.length, 0);

    // Plain Enter sends text + paneId and clears draft on success.
    input.value = 'line1\nline2';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    const enter = new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true });
    input.dispatchEvent(enter);
    await settle();
    await settle();
    assert.equal(enter.defaultPrevented, true);
    assert.deepEqual(sent, [{ url: '/api/terms/ct-comp/chat/send', body: { text: 'line1\nline2', attachments: [], paneId: '%7' } }]);
    assert.equal(input.value, '', 'draft clears after successful send');

    // Flipping to Term restores the touch bar.
    doc.querySelector('#mobile-view-toggle button[data-view-mode="terminal"]').click();
    await settle();
    assert.equal(shell.classList.contains('active-chat-open'), false, 'switching to Term restores touch bar');
  } finally {
    page.close();
  }
});

// Bug it catches (#4514 slice 2): Chat uploads pasted into tmux immediately instead of staging
// removable pills with image thumbnails, dropped paths on send, broke Terminal immediate paste,
// or swallowed failed/cancelled send responses by clearing the draft.
test('file picker, drag-drop, and clipboard image staging submit together via /chat/send; Terminal still pastes immediately', async () => {
  const sent = [];
  let sendMode = 'fail';
  const sessions = [
    sessionRow({ id: 'ct-att', cli: 'claude', label: 'chat-s', agentState: 'idle' }),
    sessionRow({ id: 'ct-term', cli: 'shell-local', kind: 'shell-local', label: 'shell-s', chatSupported: false }),
  ];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%3', cursor: 'c1', reset: false, events: [] }],
      onUpload: (_url, opts) => jsonResp({ path: `/tmp/conveyor-term-uploads/ct-att/${decodeURIComponent(opts.headers['X-File-Name'])}` }),
      onSend: (_url, body) => {
        sent.push(body);
        if (sendMode === 'fail') return jsonResp({ error: 'tmux busy' }, 409);
        if (sendMode === 'cancel') return jsonResp({ ok: true, submitted: false, cancelled: true, reason: 'stopped' });
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%3' });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-att"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // 1. File picker stages a removable pill with an image thumbnail.
    const fileInput = doc.querySelector('.chat-attach-input');
    let clicked = false;
    fileInput.click = () => { clicked = true; };
    const attachBtn = doc.querySelector('.chat-attach-btn');
    assertAttachIcon(attachBtn, 'Attach a file');
    attachBtn.click();
    assert.equal(clicked, true, 'the paper clip opens the chat file picker');
    const shotFile = new w.File(['pngdata'], 'screen shot.png', { type: 'image/png' });
    Object.defineProperty(fileInput, 'files', { configurable: true, get: () => [shotFile] });
    fileInput.dispatchEvent(new w.Event('change'));
    assert.equal(attachBtn.disabled, true, 'the paper clip is disabled during an upload');
    clicked = false;
    attachBtn.click();
    assert.equal(clicked, false, 'a disabled paper clip does not open the file picker');
    await settle();
    await settle();
    assert.equal(attachBtn.disabled, false, 'the paper clip is enabled again after the upload');
    assertAttachIcon(attachBtn, 'Attach a file');

    // 2. Drag-and-drop onto Chat pane stages (never pastes to xterm).
    const dropEv = new w.Event('drop', { bubbles: true, cancelable: true });
    dropEv.dataTransfer = { types: ['Files'], files: [new w.File(['txt'], 'notes.txt', { type: 'text/plain' })], items: [] };
    doc.querySelector('.pane[data-session-id="ct-att"] .chat-stream').dispatchEvent(dropEv);
    await settle();
    await settle();

    // 3. Clipboard image paste inside composer stages with normalized name.
    const input = doc.querySelector('.chat-input');
    const imgBlob = new w.Blob(['img'], { type: 'image/png' });
    const pasteEv = new w.Event('paste', { bubbles: true, cancelable: true });
    pasteEv.clipboardData = { files: [imgBlob], items: [] };
    input.dispatchEvent(pasteEv);
    assert.equal(pasteEv.defaultPrevented, true);
    await settle();
    await settle();

    assert.equal(adapters[0].pasteCalls.length, 0, 'Chat staging must never paste into tmux');
    const pills = [...doc.querySelectorAll('.chat-pill')];
    assert.equal(pills.length, 3, 'picker + drop + clipboard image all stage as pills');
    assert.equal(
      pills[0].querySelector('img.chat-pill-thumb').getAttribute('src'),
      '/api/terms/ct-att/file?path=%2Ftmp%2Fconveyor-term-uploads%2Fct-att%2Fscreen%20shot.png',
    );
    assert.equal(pills[2].querySelector('.chat-pill-name').textContent, 'clipboard.png');

    // Remove the middle pill (notes.txt).
    pills[1].querySelector('.chat-pill-rm').click();
    assert.equal(doc.querySelectorAll('.chat-pill').length, 2, 'removing a pill drops it from draft');

    // Failed send keeps draft and attachments and shows inline error.
    input.value = 'Check this shot';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    await settle();
    assert.equal(doc.querySelector('.chat-comp-err').hidden, false);
    assert.match(doc.querySelector('.chat-comp-err').textContent, /tmux busy/);
    assert.equal(input.value, 'Check this shot', 'failed send preserves draft');
    assert.equal(doc.querySelectorAll('.chat-pill').length, 2, 'failed send preserves pills');

    // Cancelled send reports cancelled reason and keeps draft.
    sendMode = 'cancel';
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    await settle();
    assert.match(doc.querySelector('.chat-comp-err').textContent, /cancelled/i);
    assert.equal(input.value, 'Check this shot');

    // Successful send submits text + raw unquoted paths together and clears draft/pills.
    sendMode = 'ok';
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    await settle();
    assert.deepEqual(sent.at(-1), {
      text: 'Check this shot',
      attachments: [
        '/tmp/conveyor-term-uploads/ct-att/screen shot.png',
        '/tmp/conveyor-term-uploads/ct-att/clipboard.png',
      ],
      paneId: '%3',
    });
    assert.equal(input.value, '');
    assert.equal(doc.querySelectorAll('.chat-pill').length, 0);

    // Terminal mode drop still pastes immediately.
    doc.querySelector('#srail-list .sitem[data-session-id="ct-term"]').click();
    await settle();
    sockets[1].open();
    const termDrop = new w.Event('drop', { bubbles: true, cancelable: true });
    termDrop.dataTransfer = { types: ['Files'], files: [new w.File(['ok'], 'term.txt', { type: 'text/plain' })], items: [] };
    doc.querySelector('.pane[data-session-id="ct-term"] .gcanvas').dispatchEvent(termDrop);
    await settle();
    await settle();
    assert.deepEqual(adapters[1].pasteCalls, ['/tmp/conveyor-term-uploads/ct-att/term.txt ']);
  } finally {
    page.close();
  }
});

// Bug it catches (#4514 slice 2): working state failed to swap Send->Queue and show Stop,
// queue allowed duplicate auto-sends on settle, or auto-sent during waiting approval prompts.
test('working state swaps to Queue + Stop, supports Edit/Cancel/Send now, and auto-sends once on settle', async () => {
  const sent = [];
  const stops = [];
  const sessions = [sessionRow({ id: 'ct-q', cli: 'claude', label: 'q-s', agentState: 'working' })];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%5', cursor: 'c1', reset: false, events: [] }],
      onSend: (_url, body) => {
        sent.push(body);
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%5' });
      },
      onStop: (_url, body) => {
        stops.push(body);
        return jsonResp({ ok: true, key: 'Escape', paneId: '%5' });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { doc, w, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-q"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // Queue + Stop visible while working.
    assert.equal(doc.querySelector('.chat-submit-btn').textContent, 'Queue');
    assert.equal(doc.querySelector('.chat-stop-btn').hidden, false);

    // Stop posts to /chat/stop with paneId.
    doc.querySelector('.chat-stop-btn').click();
    await settle();
    await settle();
    assert.deepEqual(stops, [{ paneId: '%5' }]);

    // Queue one follow-up.
    const input = doc.querySelector('.chat-input');
    input.value = 'First follow-up';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    assert.equal(doc.querySelector('.chat-queue').hidden, false);
    assert.match(doc.querySelector('.chat-queue-text').textContent, /First follow-up/);
    assert.equal(sent.length, 0, 'queuing while working must not send immediately');

    // Edit -> Save updates queued follow-up.
    doc.querySelector('.chat-queue-edit').click();
    const editInput = doc.querySelector('.chat-queue-input');
    assert.equal(editInput.tagName, 'DIV', 'queue edit box must not be a textarea (#4662 D1)');
    assert.equal(editInput.getAttribute('contenteditable'), 'plaintext-only');
    assert.equal(editInput.getAttribute('role'), 'textbox');
    assert.equal(editInput.getAttribute('aria-multiline'), 'true');
    assert.equal(editInput.getAttribute('aria-label'), 'Edit queued follow-up');
    assert.equal(editInput.value, 'First follow-up');
    for (const k of ['autocomplete', 'data-1p-ignore', 'data-lpignore', 'data-bwignore', 'data-form-type', 'name', 'id']) {
      assert.equal(editInput.getAttribute(k), null, `.chat-queue-input ${k}`);
    }
    assert.notEqual(editInput.getAttribute('autocorrect'), 'off');
    editInput.value = 'Edited follow-up';
    doc.querySelector('.chat-queue-save').click();
    assert.match(doc.querySelector('.chat-queue-text').textContent, /Edited follow-up/);

    // Cancel clears the queued card.
    doc.querySelector('.chat-queue-cancel').click();
    assert.equal(doc.querySelector('.chat-queue').hidden, true);

    // Queue again and steer immediately with Send now.
    input.value = 'Steer now';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    doc.querySelector('.chat-queue-send').click();
    await settle();
    await settle();
    assert.equal(sent.length, 1);
    assert.equal(sent[0].text, 'Steer now');
    assert.equal(doc.querySelector('.chat-queue').hidden, true);

    // Queue again and transition working -> waiting (OSC 7501 'blocked'; must NOT send) -> done (auto-sends ONCE).
    input.value = 'After settle';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    adapters[0].emitProgramStatus({ state: 'blocked' });
    await settle();
    assert.equal(doc.querySelector('.chat-stop-btn').hidden, true, 'blocked/waiting is no longer working');
    assert.equal(sent.length, 1, 'must not auto-send during waiting approval prompt');
    adapters[0].emitProgramStatus({ state: 'done' });
    adapters[0].emitProgramStatus({ state: 'idle' });
    await settle();
    await settle();
    assert.equal(sent.length, 2, 'queued follow-up sends exactly once on settle after waiting');
    assert.equal(sent[1].text, 'After settle');
    assert.equal(doc.querySelector('.chat-queue').hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#4514 slice 2): streaming updates or image loads jumped away from bottom or
// snapped back after explicit upward user scroll; Split panes shared tail-follow state.
test('per-pane tail-follow stays pinned through streaming and image loads, detaches on upward scroll, resumes with ↓ Latest', async () => {
  let timers;
  let pollN = 0;
  const sessions = [
    sessionRow({ id: 'ct-t1', cli: 'claude', label: 't1', agentState: 'working' }),
    sessionRow({ id: 'ct-t2', cli: 'codex', label: 't2', agentState: 'idle' }),
  ];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [
        () => {
          pollN += 1;
          if (pollN === 1) {
            return jsonResp({ source: 'claude', paneId: '%1', cursor: 'c1', reset: false, events: [{ id: 'a1', kind: 'assistant', text: '![chart](docs/a.svg)' }] });
          }
          return jsonResp({ source: 'claude', paneId: '%1', cursor: `c${pollN}`, reset: false, events: [{ id: `a${pollN}`, kind: 'assistant', text: `chunk ${pollN}` }] });
        },
      ],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-t1"]').click();
    await settle();
    await settle();

    const stream = doc.querySelector('.pane[data-session-id="ct-t1"] .chat-stream');
    const latest = doc.querySelector('.pane[data-session-id="ct-t1"] .chat-latest-btn');
    let sh = 600;
    let st = 0;
    Object.defineProperties(stream, {
      scrollHeight: { configurable: true, get: () => sh },
      clientHeight: { configurable: true, get: () => 200 },
      scrollTop: { configurable: true, get: () => st, set: (v) => { st = v; } },
    });

    // Image load while pinned keeps stream anchored to new bottom.
    sh = 900;
    const img = stream.querySelector('img');
    assert.ok(img, 'image element must exist for load check');
    img.dispatchEvent(new w.Event('load', { bubbles: false }));
    assert.equal(st, 900, 'non-bubbling img load keeps tail-follow pinned');
    assert.equal(latest.hidden, true);

    // Explicit upward scroll detaches and shows ↓ Latest.
    userWheelUp(w, stream);
    st = 300;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(latest.hidden, false, 'upward scroll shows ↓ Latest pill');

    // Streaming poll arrives while detached: must NOT jump back to bottom.
    sh = 1200;
    timers.flush(1500);
    await settle();
    await settle();
    assert.equal(st, 300, 'detached pane must not jump on streaming update');
    assert.equal(latest.hidden, false);

    // Click ↓ Latest resumes tail-follow and jumps to bottom.
    latest.click();
    assert.equal(st, 1200, '↓ Latest jumps to bottom');
    assert.equal(latest.hidden, true, '↓ Latest hides once pinned');

    // Enter Split and verify second pane's ↓ Latest stays independent.
    doc.getElementById('btn-split').click();
    await settle();
    await settle();
    const latest2 = doc.querySelector('.pane[data-session-id="ct-t2"] .chat-latest-btn');
    userWheelUp(w, stream);
    st = 400;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(latest.hidden, false, 'pane 1 detaches');
    assert.equal(latest2.hidden, true, 'pane 2 remains pinned independently');
  } finally {
    page.close();
  }
});

// Bug it catches (E1/E2/E3): renderQueue() wiped unsaved edits and stole focus on polls/typing;
// syncAgentState() sent queued follow-ups during reconnect or dropped wasWorking while editing, errored, or reconnecting;
// capture-phase Escape ignored isComposing and sent /chat/stop or closed queue edit mode.
test('queue edit survives polls/input, auto-sends after settle during edit or disconnect, and ignores IME Escape', async () => {
  const sent = [];
  const stops = [];
  let timers;
  const session = sessionRow({ id: 'ct-reg', cli: 'claude', label: 'reg-s', agentState: 'working' });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions: [session],
      chatReplies: [{ source: 'claude', paneId: '%9', cursor: 'c1', reset: false, events: [] }],
      onSend: (_url, body) => {
        sent.push(body);
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%9' });
      },
      onStop: (_url, body) => {
        stops.push(body);
        return jsonResp({ ok: true, key: 'Escape', paneId: '%9' });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-reg"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // E3: IME Escape in working .chat-input must not post /chat/stop.
    const input = doc.querySelector('.chat-input');
    input.focus();
    const imeEsc = new w.KeyboardEvent('keydown', { key: 'Escape', isComposing: true, bubbles: true, cancelable: true });
    input.dispatchEvent(imeEsc);
    const imeEsc229 = new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true });
    Object.defineProperty(imeEsc229, 'keyCode', { value: 229 });
    input.dispatchEvent(imeEsc229);
    await settle();
    assert.equal(stops.length, 0, 'IME Escape in composer must not trigger /chat/stop');

    // E1: Unsaved queue edit and focus survive composer input and 1.5s poll.
    input.value = 'Queued note';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    doc.querySelector('.chat-queue-edit').click();
    const editInput = doc.querySelector('.chat-queue-input');
    editInput.value = 'Edited unsaved';
    input.focus();
    input.value = 'Next draft';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(doc.activeElement, input, 'typing in composer must not lose focus to queue edit');
    timers.flush(1500);
    await settle();
    await settle();
    assert.equal(doc.querySelector('.chat-queue-input'), editInput, 'poll must reuse queue edit input');
    assert.equal(editInput.value, 'Edited unsaved', 'poll must not discard unsaved queue edit');

    // E3: IME Escape in .chat-queue-input must not close edit mode.
    editInput.focus();
    editInput.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', isComposing: true, bubbles: true, cancelable: true }));
    assert.ok(doc.querySelector('.chat-queue-input'), 'IME Escape must keep queue edit open');

    // E2 (edit mode): agent settles while editing, then Save auto-sends edited text once.
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    assert.equal(sent.length, 0, 'settled agent must wait while queue is in edit mode');
    doc.querySelector('.chat-queue-save').click();
    await settle();
    await settle();
    assert.equal(sent.length, 1, 'saving queue edit after settle must auto-send once');
    assert.equal(sent[0].text, 'Edited unsaved');

    // E2 (disconnect/error): queue while working, poll during WS error and 1006 reconnect, then reconnect -> sends once.
    const chatPollCount = () => page.calls.filter((c) => String(c.url).includes('/chat?')).length;
    const sbar = doc.getElementById('sbar');
    adapters[0].emitProgramStatus({ state: 'working' });
    await settle();
    input.value = 'After reconnect';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    sockets[0].dispatchEvent(new Event('error'));
    assert.equal(sbar.classList.contains('sbar-chat'), true, 'Chat mode uses Option A status bar');
    assert.equal(sbar.querySelector('.sbar-chat-left strong').textContent, 'Disconnected', 'WS error must show Disconnected');
    assert.equal(sbar.querySelector('.sbar-chat-sync').textContent, 'Paused', 'WS error pauses sync chip');
    const pollsBeforeError = chatPollCount();
    timers.flush(5000);
    await settle();
    await settle();
    assert.ok(chatPollCount() > pollsBeforeError, 'idle poll must run syncAgentState while errored');
    assert.equal(sent.length, 1, 'must not auto-send while errored');
    sockets[0].close(1006, 'drop');
    assert.match(sbar.querySelector('.sbar-chat-left .muted').textContent, /Reconnecting…/, '1006 drop while unlocked must show Reconnecting…');
    session.agentState = 'done';
    await settle();
    await settle();
    const pollsBeforeDrop = chatPollCount();
    timers.flush(5000);
    await settle();
    await settle();
    assert.ok(chatPollCount() > pollsBeforeDrop, 'idle poll must run syncAgentState while reconnecting');
    assert.ok(sockets[1], 'reconnect timer must open a replacement socket');
    assert.equal(sockets[1].readyState, 0, 'replacement socket must still be connecting before open()');
    assert.equal(sent.length, 1, 'must not auto-send while reconnecting before replacement socket opens');
    sockets[1].open();
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    await settle();
    assert.equal(sent.length, 2, 'must auto-send once after reconnecting from transient drop');
    assert.equal(sent[1].text, 'After reconnect');
  } finally {
    page.close();
  }
});

// Bug it catches (E4/E5): contextmenu intercepted right-clicks inside .pane-chat instead of leaving
// the native menu; renderPills() recreated every img.chat-pill-thumb on keystrokes and 1.5s polls.
test('Chat preserves native contextmenu and reuses attachment pill thumbnail nodes across renders', async () => {
  let timers;
  const sessions = [
    sessionRow({ id: 'ct-ctx', cli: 'claude', label: 'ctx-s', agentState: 'working' }),
    sessionRow({ id: 'ct-raw', cli: 'shell-local', kind: 'shell-local', label: 'raw-s', chatSupported: false }),
  ];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%2', cursor: 'c1', reset: false, events: [] }],
      onUpload: (_url, opts) => jsonResp({ path: `/tmp/conveyor-term-uploads/ct-ctx/${decodeURIComponent(opts.headers['X-File-Name'])}` }),
    }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-ctx"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // E4: right-click inside Chat composer leaves native contextmenu alone.
    const input = doc.querySelector('.chat-input');
    const chatMenuEv = new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 40, clientY: 40 });
    input.dispatchEvent(chatMenuEv);
    assert.equal(chatMenuEv.defaultPrevented, false, 'Chat contextmenu must not be prevented');
    assert.equal(doc.getElementById('term-ctx-menu').hidden, true, 'terminal menu must stay hidden in Chat');

    // E5: thumbnail img stays the exact same node across composer typing, 1.5s poll, and sibling removal.
    const dropEv = new w.Event('drop', { bubbles: true, cancelable: true });
    dropEv.dataTransfer = {
      types: ['Files'],
      files: [
        new w.File(['a'], 'first.png', { type: 'image/png' }),
        new w.File(['b'], 'second.png', { type: 'image/png' }),
      ],
      items: [],
    };
    doc.querySelector('.pane[data-session-id="ct-ctx"] .chat-stream').dispatchEvent(dropEv);
    await settle();
    await settle();
    const secondImg = doc.querySelectorAll('img.chat-pill-thumb')[1];
    assert.ok(secondImg, 'second attachment thumbnail must exist');
    input.value = 'typing';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    timers.flush(1500);
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('img.chat-pill-thumb')[1], secondImg, 'keystrokes and polls must not recreate pill img');
    doc.querySelectorAll('.chat-pill-rm')[0].click();
    assert.equal(doc.querySelectorAll('img.chat-pill-thumb').length, 1);
    assert.equal(doc.querySelector('img.chat-pill-thumb'), secondImg, 'removing first pill keeps second pill img mounted');

    // Terminal mode still opens the custom contextmenu.
    doc.querySelector('#srail-list .sitem[data-session-id="ct-raw"]').click();
    await settle();
    sockets[1].open();
    const termMenuEv = new w.MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 40, clientY: 40 });
    doc.querySelector('.pane[data-session-id="ct-raw"] .gcanvas').dispatchEvent(termMenuEv);
    assert.equal(termMenuEv.defaultPrevented, true, 'Terminal contextmenu opens custom menu');
    assert.equal(doc.getElementById('term-ctx-menu').hidden, false);
  } finally {
    page.close();
  }
});

// Bug it catches (#4545, E1/E2/E3): machine messages showed as user bubbles, empty system/thought/assistant
// rows broke runs, steps showed as separate boxes without descriptions/failures/spinner, open runs collapsed
// and jumped on poll, split-poll tool results dropped durationSec, leading image-refs after tool/thinking
// attached to the prior user bubble, and attached pictures leaked /var/ or [Image text.
test('Chat folds steps into one run, shows machine lines/folds, live spinner, open-run persistence, and attached pictures', async () => {
  const checklist = { id: 'list2', kind: 'tool', rev: 1, tool: 'TodoWrite', status: 'pending', steps: [
    { title: 'Read', status: 'done' }, { title: 'Check', status: 'in_progress' }, { title: 'Report', status: 'pending' },
  ] };
  const events1 = [
    {
      id: 'u1',
      kind: 'user',
      rev: 1,
      text: 'The chat is broken [Image #1] [Image #2]',
      images: [
        { path: '/var/folders/a/shot1.png', name: 'shot1.png' },
        { path: '/var/folders/a/shot2.png', name: 'shot2.png' },
      ],
    },
    { id: 'u2', kind: 'user', rev: 1, text: 'Why did <task-notification> show up?' },
    { id: 'm-empty', kind: 'meta', rev: 1, metaType: 'system', text: '' },
    { id: 'a1', kind: 'assistant', rev: 1, text: 'Checking now.' },
    { ...checklist, id: 'list1', status: 'ok', steps: [{ title: 'Read', status: 'in_progress' }] },
    { id: 'b1', kind: 'tool', rev: 2, tool: 'Bash', stepKind: 'run', label: 'Search tags', input: { command: 'grep a', description: 'Search tags' }, output: 'hit-1', status: 'ok', durationSec: 2 },
    { id: 'b2', kind: 'tool', rev: 2, tool: 'Bash', stepKind: 'run', label: 'Check hooks', input: { command: 'grep b', description: 'Check hooks' }, output: 'hit-2', status: 'ok', durationSec: 3 },
    { id: 'th-empty', kind: 'thinking', rev: 1, text: '   ' },
    { id: 'a-blank', kind: 'assistant', rev: 1, text: '\n\n' },
    { id: 'b3', kind: 'tool', rev: 2, tool: 'Bash', stepKind: 'run', label: 'Inspect images', input: { command: 'grep c', description: 'Inspect images' }, output: 'hit-3', status: 'ok', durationSec: 1 },
    { id: 'b4', kind: 'tool', rev: 2, tool: 'Bash', stepKind: 'run', label: 'Verify fail', input: { command: 'grep d', description: 'Verify fail' }, output: 'boom', isError: true, status: 'error', durationSec: 1 },
    checklist,
    { ...checklist, id: 'list3', rev: 2, status: 'error', isError: true, output: 'Rejected',
      steps: [{ title: 'Report', status: 'done' }] },
    { id: 'b5', kind: 'tool', rev: 1, tool: 'Bash', stepKind: 'run', label: 'Run unit tests', input: { command: 'npm test', description: 'Run unit tests' }, status: 'pending', ts: '2026-12-30T05:00:00Z' },
    { id: 'm-notif-ok', kind: 'meta', rev: 1, metaType: 'task-notification', status: 'ok', text: 'Background command "Prep" completed (exit code 0)' },
    { id: 'm-bg-fail', kind: 'meta', rev: 1, metaType: 'task-notification', status: 'error', exitCode: 1, text: 'Background command failed (exit code 1)', detail: 'lint boom' },
    { id: 'm-hook', kind: 'meta', rev: 1, metaType: 'hook', hookKind: 'conveyor', hookName: 'Stop', text: 'Conveyor: conveyor-belt: idle', detail: 'Conveyor: conveyor-belt: idle at 2026-12-30T15:00:00Z' },
    { id: 'a2', kind: 'assistant', rev: 1, text: 'Done.' },
  ];
  const events2 = [
    { id: 'list2', kind: 'tool', rev: 2, status: 'ok', output: 'updated' },
    { id: 'b5', kind: 'tool', rev: 2, tool: '', input: null, output: 'passed', status: 'ok', ts: '2026-12-30T05:00:05Z' },
  ];
  let timers;
  const session = sessionRow({ id: 'ct-4545', repo: 'conveyor-belt', agentState: 'working', chatSupported: true });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({
      sessions: [session],
      chatReplies: [
        { cursor: 'c1', reset: false, events: events1 },
        { cursor: 'c2', reset: false, events: events2 },
      ],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.Date.now = () => Date.parse('2026-12-30T12:00:00Z');
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-4545"]').click();
    await settle();
    await settle();

    const stream = doc.querySelector('.chat-stream');
    // D9: one user bubble with two small pictures and no /var/ or [Image text; broken image shows Picture not available.
    const bubbles = stream.querySelectorAll('.chat-ububble');
    assert.equal(bubbles.length, 2, 'only typed user messages render as user bubbles');
    assert.equal(bubbles[0].querySelectorAll('.chat-thumb').length, 2);
    assert.doesNotMatch(bubbles[0].textContent, /\/var\/|\[Image/);
    bubbles[0].querySelectorAll('.chat-thumb img')[1].dispatchEvent(new w.Event('error'));
    assert.equal(bubbles[0].querySelectorAll('.chat-thumb .chat-img-err')[1].textContent, 'Picture not available');
    assert.doesNotMatch(bubbles[0].textContent, /shot2\.png|\/var\//);

    // D4: typed message quoting <task-notification> stays a user bubble.
    assert.equal(bubbles[1].textContent, 'Why did <task-notification> show up?');

    // D1-D4 (#4601): success bg notification hidden, orphan failure and hook render as quiet closed folds (not .chat-fold boxes).
    assert.equal(stream.querySelectorAll('.chat-meta').length, 0);
    assert.equal(stream.querySelectorAll('details.chat-fold.chat-meta-fold').length, 0);
    const metaFolds = [...stream.querySelectorAll('details.chat-meta-fold.chat-meta-quiet')];
    assert.equal(metaFolds.length, 2);
    assert.equal(metaFolds[0].open, false);
    assert.equal(metaFolds[0].querySelector('summary').textContent, 'Background command failed (exit code 1)');
    assert.equal(metaFolds[0].querySelector('pre').textContent, 'lint boom');
    assert.equal(metaFolds[1].open, false);
    assert.equal(metaFolds[1].querySelector('summary').textContent, 'Conveyor: idle');
    assert.doesNotMatch(metaFolds[1].querySelector('pre').textContent, /2026-12-30T15:00:00Z/);
    assert.doesNotMatch(stream.textContent, /Background command "Prep"|blocking error from command/);

    // D5, D6, D7, E2: one closed line for 4 Bash calls + empty thought and blank assistant skipped + 1 failed.
    const runFolds = stream.querySelectorAll('details.chat-run-fold');
    assert.equal(runFolds.length, 1, 'blank assistant text must not split the run');
    const runFold = runFolds[0];
    assert.equal(runFold.open, false);
    // Only the latest checklist stays above the fold, without adding either update to the command count.
    assert.equal(stream.querySelectorAll('.chat-checklist').length, 1);
    // A rejected update keeps its error row without replacing the last live list.
    const rejected = runFold.previousElementSibling;
    assert.equal(rejected.dataset.stepId, 'list3');
    assert.equal(rejected.querySelector('.chat-err').textContent, 'failed');
    const card = rejected.previousElementSibling;
    assert.equal(card.querySelector('.chat-checklist-count').textContent, '1 of 3 done');
    assert.deepEqual([...card.querySelectorAll('.chat-checklist-item')].map((row) => row.textContent),
      ['✓Read', '◐Check', '○Report']);
    assert.match(runFold.querySelector('.chat-run-label').textContent, /^Ran 4 commands$/);
    assert.equal(runFold.querySelector('.chat-err').textContent, '1 failed');
    assert.equal(stream.querySelectorAll('.chat-thinking-text').length, 0, 'empty thought renders no line');
    assert.deepEqual(
      [...stream.querySelectorAll('.chat-abubble')].map((b) => b.textContent.trim()),
      ['Checking now.', 'Done.'],
      'blank assistant text must not render an empty bubble',
    );

    // Open the run and verify 4 step descriptions + output inside.
    runFold.open = true;
    const steps = runFold.querySelectorAll('.chat-step');
    assert.deepEqual(
      [...steps].map((s) => s.querySelector('.chat-step-label').textContent),
      ['Search tags', 'Check hooks', 'Inspect images', 'Verify fail'],
    );
    assert.equal(steps[0].querySelector('pre').textContent, 'hit-1');
    assert.equal(steps[3].querySelector('.chat-err').textContent, 'failed');

    // D8, E1: pending step shows below the run with spinner; when result arrives in a later poll without
    // durationSec, mergeChatEvents preserves start ts and computes durationSec (5s -> 12s run total).
    const activeStep = stream.querySelector('.chat-run > details.chat-step.is-now');
    assert.ok(activeStep, 'pending call shows under the run');
    assert.equal(activeStep.querySelector('.chat-step-label').textContent, 'Run unit tests');
    let sh = 900;
    let st = 250;
    Object.defineProperties(stream, {
      scrollHeight: { configurable: true, get: () => sh },
      clientHeight: { configurable: true, get: () => 200 },
      scrollTop: { configurable: true, get: () => st, set: (v) => { st = v; } },
    });
    st = 500;
    stream.dispatchEvent(new w.Event('scroll'));
    userWheelUp(w, stream);
    st = 200;
    stream.dispatchEvent(new w.Event('scroll'));
    sh = 1100;
    timers.flush(1500);
    await settle();
    await settle();
    assert.equal(stream.querySelectorAll('.chat-step.is-now').length, 0, 'spinner disappears once result arrives');
    const updatedFold = stream.querySelector('details.chat-run-fold');
    assert.equal(updatedFold.open, true, 'open run stays open across poll');
    assert.equal(stream.querySelectorAll('.chat-checklist .is-in_progress').length, 1, 'result keeps the live checklist');
    assert.match(updatedFold.querySelector('.chat-run-label').textContent, /^Ran 5 commands$/);
    const b5Start = new Date('2026-12-30T05:00:00Z');
    const b5Dt = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' }).format(b5Start);
    const b5T = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' }).format(b5Start);
    assert.equal(updatedFold.querySelector('.chat-run-time').textContent, `${b5Dt}\u00a0· 12s`, 'split-poll tool duration adds to run total');
    assert.equal(updatedFold.querySelectorAll('.chat-step')[4].querySelector('.chat-step-meta').textContent, `${b5T}\u00a0· 5s`);
    assert.equal(st, 200, 'detached scroll position does not jump on update');

    // E1/E4 unit edge cases: preserve start ts & durationSec only on pending -> ok/error; ignore re-emits, partial pending output, unknown status, and clock skew.
    const m = w.DASH_TERM_CHAT.mergeChatEvents;
    const tStart = '2026-12-30T05:00:10Z';
    const tEnd = '2026-12-30T05:00:14Z';
    const mergedOk = m(
      [{ id: 't1', kind: 'tool', rev: 1, status: 'pending', ts: tStart, tool: 'Bash', output: null }],
      [{ id: 't1', kind: 'tool', rev: 2, status: 'ok', ts: tEnd, tool: '', output: 'ok' }],
      false,
    )[0];
    assert.equal(mergedOk.ts, tStart);
    assert.equal(mergedOk.durationSec, 4);
    const mergedKeep = m([mergedOk], [{ id: 't1', kind: 'tool', rev: 3, status: 'ok', ts: '2026-12-30T05:00:20Z', durationSec: undefined, output: 'ok2' }], false)[0];
    assert.equal(mergedKeep.durationSec, 4);
    const mergedErr = m(
      [{ id: 't2', kind: 'tool', rev: 1, status: 'pending', ts: tStart, tool: 'Bash', output: null }],
      [{ id: 't2', kind: 'tool', rev: 2, status: 'error', ts: tEnd, isError: true, output: null }],
      false,
    )[0];
    assert.equal(mergedErr.ts, tStart);
    assert.equal(mergedErr.durationSec, 4);
    const mergedSkew = m(
      [{ id: 't3', kind: 'tool', rev: 1, status: 'pending', ts: tEnd, tool: 'Bash', output: null }],
      [{ id: 't3', kind: 'tool', rev: 2, status: 'ok', ts: tStart, output: 'ok' }],
      false,
    )[0];
    assert.equal(mergedSkew.durationSec, undefined);
    const mergedPending = m(
      [{ id: 't4', kind: 'tool', rev: 1, status: 'pending', ts: tStart, tool: 'Bash', output: null }],
      [{ id: 't4', kind: 'tool', rev: 2, status: 'pending', ts: tEnd, output: 'partial' }],
      false,
    )[0];
    assert.equal(mergedPending.durationSec, undefined);
    // E4: re-emitting an already-completed OpenCode tool with newer msg time_updated must not invent durationSec.
    const mergedReemit = m(
      [{ id: 'm2:2', kind: 'tool', rev: 2200, status: 'ok', ts: '1970-01-01T00:00:02.200Z', tool: 'shell', output: 'ok' }],
      [{ id: 'm2:2', kind: 'tool', rev: 32200, status: 'ok', ts: '1970-01-01T00:00:32.200Z', tool: 'shell', output: 'ok' }],
      false,
    )[0];
    assert.equal(mergedReemit.ts, '1970-01-01T00:00:02.200Z');
    assert.equal(mergedReemit.durationSec, undefined);
    // Unknown non-terminal status must not compute durationSec either.
    const mergedUnknown = m(
      [{ id: 't5', kind: 'tool', rev: 1, status: 'pending', ts: tStart, tool: 'Bash', output: null }],
      [{ id: 't5', kind: 'tool', rev: 2, status: 'running', ts: tEnd, output: 'partial' }],
      false,
    )[0];
    assert.equal(mergedUnknown.durationSec, undefined);

    // E3: tool or thinking without assistant text resets lastUserIdx so u2's leading image-ref stays with u2.
    const attach = w.DASH_TERM_CHAT_RUN.attachImageRefs;
    const imgRef = { id: 'ir', kind: 'meta', metaType: 'image-ref', images: [{ path: '/var/folders/b/u2.png', name: 'u2.png' }] };
    for (const mid of [
      { id: 'tl', kind: 'tool', tool: 'Bash', status: 'ok' },
      { id: 'th', kind: 'thinking', text: 'checking' },
      { id: 'th0', kind: 'thinking', text: '' },
    ]) {
      const out = attach([
        { id: 'u1', kind: 'user', text: 'first' },
        mid,
        imgRef,
        { id: 'u2', kind: 'user', text: 'second' },
      ]);
      const users = out.filter((ev) => ev.kind === 'user');
      assert.equal(users[0].images, undefined, `${mid.kind} must prevent u2 image-ref from attaching to u1`);
      assert.deepEqual(Array.from(users[1].images, (i) => i.path), ['/var/folders/b/u2.png'], `${mid.kind} must keep u2 image-ref for u2`);
    }
    const kept = attach([
      { id: 'u1', kind: 'user', text: 'first' },
      { id: 'ms', kind: 'meta', metaType: 'system', text: '' },
      imgRef,
    ]);
    assert.deepEqual(Array.from(kept[0].images, (i) => i.path), ['/var/folders/b/u2.png'], 'empty system meta must not block trailing image-ref');
  } finally {
    page.close();
  }
});

// Bug it catches (#4549 D1/D2/D5/D6/D7/D8/D9): transcript images didn't dedup against gone paths,
// tool-result images didn't show in open step with picture sign, video/audio/PDF didn't render players/cards,
// user bubbles showed raw Markdown, tables ignored separator alignment, and lightbox lacked arrows/zoom.
test('Chat renders transcript/tool images, video/audio/PDF cards, formatted user bubbles, aligned tables, and lightbox gallery', async () => {
  const ref1 = 'j:a1b2c3d4:0:c.0';
  const ref2 = 'j:a1b2c3d4:120:t.0.1';
  const ref3 = 'j:a1b2c3d4:240:c.0';
  const events = [
    {
      id: 'u-md',
      kind: 'user',
      rev: 1,
      text: 'Line one\nLine two\n\n- item a\n- item b\n\n```js\nconst x = 1;\n```\n\nhttps://example.com/ok\n<img onerror=alert(1) src=x> [Image: source: /gone/dup.png]',
      images: [{ ref: ref1, mime: 'image/png', size: 1024 }],
    },
    {
      id: 'u-grid',
      kind: 'user',
      rev: 1,
      text: 'Two shots',
      images: [
        { ref: ref1, mime: 'image/png', size: 512 },
        { ref: ref3, mime: 'image/jpeg', size: 2048 },
      ],
    },
    {
      id: 'u-big',
      kind: 'user',
      rev: 1,
      text: 'Oversized pic',
      images: [{ ref: 'j:a1b2c3d4:400:c.0', mime: 'image/png', size: 26 * 1024 * 1024, tooLarge: true }],
    },
    {
      id: 't-pic',
      kind: 'tool',
      rev: 2,
      tool: 'Read',
      input: { file_path: '/tmp/shot.png' },
      output: 'loaded',
      status: 'ok',
      images: [{ ref: ref2, mime: 'image/png', size: 2048 }],
    },
    {
      id: 'a-media',
      kind: 'assistant',
      rev: 1,
      text: [
        'Clip: /tmp/demo.mp4',
        'Audio: [voice](/tmp/note.mp3)',
        'Doc: [spec](/tmp/spec.pdf)',
        'Remote: ![ext](https://example.com/pic.png)',
        'Remote vid: [vid](https://example.com/v.mp4)',
        '',
        '| Col L | Col R | Col C |',
        '|:--|--:|:--:|',
        '| a | 1 | c |',
      ].join('\n'),
    },
  ];
  const session = sessionRow({ id: 'ct-4549', chatSupported: true });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({ sessions: [session], chatReplies: [{ cursor: 'c1', reset: false, events }] }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-4549"]').click();
    await settle();
    await settle();

    const stream = doc.querySelector('.chat-stream');
    const bubbles = stream.querySelectorAll('.chat-ububble');

    // D8: user bubble formats list, code block, https link, single line break, and keeps raw HTML as text.
    assert.ok(bubbles[0].querySelector('.chat-list li'));
    assert.ok(bubbles[0].querySelector('.chat-code[data-lang="js"]'));
    assert.ok(bubbles[0].querySelector('a[href="https://example.com/ok"]'));
    assert.equal(bubbles[0].querySelectorAll('img[onerror]').length, 0);
    assert.match(bubbles[0].textContent, /<img onerror=alert\(1\) src=x>/);
    assert.match(bubbles[0].querySelector('.chat-p').textContent, /Line one\nLine two/);

    // D5: transcript ref + gone [Image: source: ...] dedups to exactly one picture served via /chat/media.
    const u0Thumbs = bubbles[0].querySelectorAll('.chat-thumb');
    assert.equal(u0Thumbs.length, 1);
    assert.equal(u0Thumbs[0].querySelector('img').getAttribute('src'), `/api/terms/ct-4549/chat/media?ref=${encodeURIComponent(ref1)}`);

    // Grid layout for 2+ pictures and lightbox gallery arrows + actual-size toggle.
    assert.ok(bubbles[1].querySelector('.chat-pics.is-grid'));
    const gThumbs = bubbles[1].querySelectorAll('.chat-thumb');
    assert.equal(gThumbs.length, 2);
    gThumbs[0].click();
    const lb = doc.getElementById('chat-lightbox');
    assert.equal(lb.hidden, false);
    assert.equal(doc.getElementById('chat-lightbox-prev').hidden, false);
    assert.equal(doc.getElementById('chat-lightbox-count').textContent, '1 / 2');
    doc.getElementById('chat-lightbox-next').click();
    assert.equal(doc.getElementById('chat-lightbox-count').textContent, '2 / 2');
    assert.equal(doc.getElementById('chat-lightbox-img').getAttribute('src'), `/api/terms/ct-4549/chat/media?ref=${encodeURIComponent(ref3)}`);
    doc.getElementById('chat-lightbox-img').click();
    assert.ok(doc.getElementById('chat-lightbox-img').classList.contains('is-actual'));
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowLeft', bubbles: true, cancelable: true }));
    assert.equal(doc.getElementById('chat-lightbox-count').textContent, '1 / 2');
    assert.equal(doc.getElementById('chat-lightbox-img').classList.contains('is-actual'), false);
    doc.getElementById('chat-lightbox-close').click();
    assert.equal(lb.hidden, true);

    // D6: tooLarge descriptor renders Too large to show here with size.
    assert.match(bubbles[2].textContent, /Too large to show here \(26\.0 MiB\)/);

    // D2: tool result picture appears inside the step with a picture sign on its summary.
    const step = stream.querySelector('.chat-step');
    assert.ok(step.querySelector('.chat-step-img-sign'));
    const stepImg = step.querySelector('.chat-thumb img');
    assert.ok(stepImg);
    assert.equal(stepImg.getAttribute('src'), `/api/terms/ct-4549/chat/media?ref=${encodeURIComponent(ref2)}`);

    // D7: MP4 and MP3 render <video controls> and <audio controls> without autoplay; PDF renders card with Open.
    const video = stream.querySelector('video.chat-video');
    assert.ok(video);
    assert.equal(video.controls, true);
    assert.equal(video.autoplay, false);
    assert.equal(video.hasAttribute('autoplay'), false);
    assert.equal(video.getAttribute('src'), '/api/terms/ct-4549/file?path=%2Ftmp%2Fdemo.mp4');

    const audio = stream.querySelector('audio.chat-audio');
    assert.ok(audio);
    assert.equal(audio.controls, true);
    assert.equal(audio.autoplay, false);
    assert.equal(audio.getAttribute('src'), '/api/terms/ct-4549/file?path=%2Ftmp%2Fnote.mp3');

    const pdfCard = stream.querySelector('.chat-media-card.is-pdf');
    assert.ok(pdfCard);
    assert.equal(pdfCard.querySelector('.chat-media-open').textContent, 'Open');
    assert.equal(pdfCard.querySelector('.chat-media-open').getAttribute('href'), '/api/terms/ct-4549/file?path=%2Ftmp%2Fspec.pdf');

    // External URLs stay safe links, never loaded in img/video/audio.
    assert.ok(stream.querySelector('a[href="https://example.com/pic.png"]'));
    assert.ok(stream.querySelector('a[href="https://example.com/v.mp4"]'));
    assert.equal(stream.querySelectorAll('img[src^="https://"], video[src^="https://"], audio[src^="https://"]').length, 0);

    // D9: table alignment from separator line |:--|--:|:--:|.
    const ths = stream.querySelectorAll('.chat-table thead th');
    const tds = stream.querySelectorAll('.chat-table tbody td');
    assert.equal(ths[0].style.textAlign, 'left');
    assert.equal(ths[1].style.textAlign, 'right');
    assert.equal(ths[2].style.textAlign, 'center');
    assert.equal(tds[1].style.textAlign, 'right');

    // Bug (#4549 E4/E5/E6/E8/E9) regression checks.
    const md = w.DASH_TERM_CHAT_MD;
    // E4: bare local image path renders once; backticked and Markdown image paths do not duplicate transcript refs.
    const bareBubble = md.renderUserBubble(doc, { id: 'u-bare', kind: 'user', text: 'Check /tmp/conveyor-term-images/ct-1/shot.png' }, { sessionId: 'ct-4549' });
    assert.equal(bareBubble.querySelectorAll('.chat-thumb').length, 1);
    assert.equal(bareBubble.querySelectorAll('.chat-img-card').length, 0);
    const refDupBubble = md.renderUserBubble(doc, {
      id: 'u-refdup',
      kind: 'user',
      text: 'See `/tmp/a/shot.png` and ![shot](/tmp/a/shot.png)',
      images: [{ ref: ref1, mime: 'image/png', name: 'shot.png', size: 100 }],
    }, { sessionId: 'ct-4549' });
    assert.equal(refDupBubble.querySelectorAll('.chat-thumb').length, 1);
    assert.equal(refDupBubble.querySelectorAll('.chat-img-card').length, 0);

    // E5: renderUserBubble preserves indentation in fenced code blocks and nested lists.
    const indentBubble = md.renderUserBubble(doc, {
      id: 'u-indent',
      kind: 'user',
      text: '```python\ndef f():\n    return 1\n```\n\n- top\n  - nested',
    }, { sessionId: 'ct-4549' });
    assert.match(indentBubble.querySelector('.chat-code-pre code').textContent, /\n    return 1/);
    assert.match(indentBubble.textContent, /nested/);

    // E6: backticked local video, audio, PDF, and archive paths render players/cards.
    const btMedia = md.renderAssistantBubble(doc, {
      id: 'a-bt',
      kind: 'assistant',
      text: '`/tmp/demo.mp4` `/tmp/note.mp3` `/tmp/spec.pdf` `/tmp/pkg.zip`',
    }, { sessionId: 'ct-4549' });
    assert.ok(btMedia.querySelector('video.chat-video'));
    assert.ok(btMedia.querySelector('audio.chat-audio'));
    assert.ok(btMedia.querySelector('.chat-media-card.is-pdf'));
    assert.ok(btMedia.querySelector('.chat-media-card.is-file'));

    // E8: lightbox pan drag >3px clears panDrag on pointerup even when click does not fire on img.
    gThumbs[0].click();
    const lbImg = doc.getElementById('chat-lightbox-img');
    const lbBody = doc.getElementById('chat-lightbox-body');
    assert.equal(lbImg.draggable, false);
    lbImg.click();
    assert.equal(lbImg.classList.contains('is-actual'), true);
    lbBody.scrollLeft = 10;
    lbBody.scrollTop = 20;
    const pEv = (type, x, y, extra = {}) => Object.assign(new w.Event(type, { bubbles: true }), { clientX: x, clientY: y, button: 0, ...extra });
    lbBody.dispatchEvent(pEv('pointerdown', 100, 100));
    lbBody.dispatchEvent(pEv('pointermove', 80, 70));
    assert.equal(lbBody.scrollLeft, 30);
    assert.equal(lbBody.scrollTop, 50);
    doc.dispatchEvent(pEv('pointerup', 80, 70));
    lbBody.dispatchEvent(pEv('pointermove', 40, 20));
    assert.equal(lbBody.scrollLeft, 30, 'panDrag must not remain active after pointerup');
    assert.equal(lbBody.scrollTop, 50, 'panDrag must not remain active after pointerup');
    doc.getElementById('chat-lightbox-close').click();

    // E9: assistant multi-image grid caps .chat-img-preview at 240px in terminal.css.
    const css = readDash('terminal.css');
    assert.match(css, /\.chat-pics\.is-grid\s+\.chat-thumb-img,\s*\.chat-pics\.is-grid\s+\.chat-img-preview\s*\{[^}]*max-height:\s*240px/);
  } finally {
    page.close();
  }
});

// Bug it catches (#4558): Display had no Default view control, switching Chat / Term overwrote the saved default,
// changing the default risked switching open sessions, or a leftover chatByCli entry overrode viewMode.
test('Display Default view sets saved viewMode without switching open sessions and Chat / Term leaves it unchanged', async () => {
  const sessions = [
    sessionRow({ id: 'ct-claude', cli: 'claude', label: 'claude-s', chatSupported: true }),
    sessionRow({ id: 'ct-codex', cli: 'codex', label: 'codex-s', chatSupported: true }),
    sessionRow({ id: 'ct-sh', kind: 'shell-local', cli: 'shell-local', label: 'plain shell', chatSupported: false }),
  ];
  const router = makeChatRouter({ sessions, chatReplies: [{ cursor: 'c1', reset: false, events: [] }] });
  const page = await bootTerminalPage({ width: 1280, fetchHandler: router, setup: loadLinksHelper });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-claude"]').click();
    await settle();
    await settle();
    const pane = doc.querySelector('.pane[data-session-id="ct-claude"]');
    assert.equal(pane.classList.contains('is-chat-open'), false);

    doc.getElementById('btn-display').click();
    const btnChat = doc.querySelector('#display-popover [data-default-view="chat"]');
    const btnTerm = doc.querySelector('#display-popover [data-default-view="terminal"]');
    assert.equal(btnTerm.getAttribute('aria-pressed'), 'true');
    assert.equal(btnChat.getAttribute('aria-pressed'), 'false');

    btnChat.click();
    assert.equal(btnChat.getAttribute('aria-pressed'), 'true');
    assert.equal(btnTerm.getAttribute('aria-pressed'), 'false');
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).viewMode, 'chat');
    assert.equal(pane.classList.contains('is-chat-open'), false, 'open session keeps its view when default changes');
  } finally {
    page.close();
  }

  // Reload with viewMode: 'chat': every chat-supported CLI opens in Chat, plain shell opens in Terminal,
  // and switching with toolbar or mobile Chat / Term does not overwrite viewMode.
  const reloaded = await bootTerminalPage({
    width: 1280,
    fetchHandler: router,
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = reloaded;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-claude"]').click();
    await settle();
    await settle();
    assert.equal(doc.querySelector('.pane[data-session-id="ct-claude"]').classList.contains('is-chat-open'), true);
    doc.querySelector('#srail-list .sitem[data-session-id="ct-codex"]').click();
    await settle();
    await settle();
    assert.equal(doc.querySelector('.pane[data-session-id="ct-codex"]').classList.contains('is-chat-open'), true);
    doc.querySelector('#srail-list .sitem[data-session-id="ct-sh"]').click();
    await settle();
    await settle();
    assert.equal(doc.querySelector('.pane[data-session-id="ct-sh"]').classList.contains('is-chat-open'), false);

    doc.querySelector('#srail-list .sitem[data-session-id="ct-claude"]').click();
    await settle();
    await settle();
    doc.querySelector('#view-toggle button[data-view-mode="terminal"]').click();
    await settle();
    assert.equal(doc.querySelector('.pane[data-session-id="ct-claude"]').classList.contains('is-chat-open'), false);
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).viewMode, 'chat');
  } finally {
    reloaded.close();
  }

  // Old saved chatByCli is ignored on open and in Display.
  const legacy = await bootTerminalPage({
    width: 390,
    fetchHandler: router,
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'terminal', chatByCli: { claude: 'chat' } }));
    },
  });
  try {
    const { w, doc } = legacy;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-claude"]').click();
    await settle();
    await settle();
    assert.equal(doc.querySelector('.pane[data-session-id="ct-claude"]').classList.contains('is-chat-open'), false);
    doc.getElementById('btn-display').click();
    assert.equal(doc.querySelector('#display-popover [data-default-view="terminal"]').getAttribute('aria-pressed'), 'true');
    assert.equal(doc.querySelector('#display-popover [data-default-view="chat"]').getAttribute('aria-pressed'), 'false');
    // Mobile Chat / Term switches only this session without writing viewMode.
    doc.querySelector('#mobile-view-toggle button[data-view-mode="chat"]').click();
    await settle();
    assert.equal(doc.querySelector('.pane[data-session-id="ct-claude"]').classList.contains('is-chat-open'), true);
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).viewMode, 'terminal');
  } finally {
    legacy.close();
  }
});

// Bug it catches (#4553): composer stayed fixed height instead of growing to 8 lines / 40% viewport
// and scrolling after, failed to reset after send or clear, or stopped keeping tail-follow pinned.
test('composer grows to 8 lines, caps at 40% visualViewport and scrolls, keeps tail-follow, and resets on send/clear', async () => {
  const sent = [];
  const session = sessionRow({ id: 'ct-grow', cli: 'claude', label: 'grow-s', agentState: 'idle' });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions: [session],
      chatReplies: [{ source: 'claude', paneId: '%4', cursor: 'c1', reset: false, events: [{ id: 'u1', kind: 'user', text: 'hi' }] }],
      onSend: (_url, body) => {
        sent.push(body);
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%4' });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      Object.defineProperty(w, 'innerHeight', { configurable: true, value: 800 });
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-grow"]').click();
    await settle();
    await settle();

    const input = doc.querySelector('.chat-input');
    const stream = doc.querySelector('.chat-stream');
    let lineH = 20;
    const origGetCS = w.getComputedStyle.bind(w);
    w.getComputedStyle = (el) => {
      if (el === input) {
        return {
          lineHeight: `${lineH}px`,
          fontSize: '12.5px',
          paddingTop: '0px',
          paddingBottom: '0px',
          borderTopWidth: '0px',
          borderBottomWidth: '0px',
          boxSizing: 'border-box',
        };
      }
      return origGetCS(el);
    };
    const scrollHeights = { value: 40 };
    Object.defineProperty(input, 'scrollHeight', { configurable: true, get: () => scrollHeights.value });
    let streamScrollH = 1000;
    Object.defineProperty(stream, 'scrollHeight', { configurable: true, get: () => streamScrollH });
    Object.defineProperty(stream, 'clientHeight', { configurable: true, get: () => 400 });

    // Start at bottom (scrollHeight - clientHeight = 600 keeps tailFollow = true while below 1000).
    // Growing to 8 lines must call scrollToBottom via onInputResize, advancing scrollTop from 600 to 1000.
    stream.scrollTop = 600;
    stream.dispatchEvent(new w.Event('scroll'));
    scrollHeights.value = 160;
    input.value = Array.from({ length: 8 }, (_, i) => `line ${i + 1}`).join('\n');
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(input.style.height, '160px', '8 lines must ask for 8 lines of height');
    assert.equal(input.style.overflowY, 'hidden', '8 lines must not scroll yet');
    assert.equal(stream.scrollTop, 1000, 'tail-follow stays at bottom while box grows');

    // 20 lines stays capped at 8 lines (160px) and scrolls inside.
    scrollHeights.value = 400;
    input.value = Array.from({ length: 20 }, (_, i) => `line ${i + 1}`).join('\n');
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(input.style.height, '160px', '20 lines must stay capped at 8 lines');
    assert.equal(input.style.overflowY, 'auto', '20 lines must scroll inside');

    // Smaller visualViewport (keyboard open) caps height at 40% of visible height (300 * 0.4 = 120px).
    const vv = new w.EventTarget();
    vv.height = 300;
    Object.defineProperty(w, 'visualViewport', { configurable: true, value: vv });
    w.dispatchEvent(new w.Event('resize'));
    assert.equal(input.style.height, '120px', 'small viewport caps box at 40% of visible height');
    assert.equal(input.style.overflowY, 'auto');

    // Restore tall viewport and confirm deleting all text returns to first height without yanking scrolled-up user.
    vv.height = 800;
    userWheelUp(w, stream);
    stream.scrollTop = 100;
    stream.dispatchEvent(new w.Event('scroll'));
    scrollHeights.value = 40;
    input.value = '';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(input.style.height, '', 'clearing draft returns box to first height');
    assert.equal(input.style.overflowY, 'hidden');
    assert.equal(stream.scrollTop, 100, 'shrinking must not yank scrolled-up reader');

    // Grow again and send: after send, box returns to its first height.
    scrollHeights.value = 160;
    input.value = Array.from({ length: 8 }, (_, i) => `send ${i + 1}`).join('\n');
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(input.style.height, '160px');
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    await settle();
    assert.equal(sent.length, 1);
    assert.equal(input.value, '');
    assert.equal(input.style.height, '', 'after send, box returns to first height');
    assert.equal(input.style.overflowY, 'hidden');

    // Emit a newer idle state after the accepted send so Cmd+Enter sends instead of queuing.
    page.sockets[0].open();
    page.adapters[0].emitProgramStatus({ state: 'idle', label: 'done' });
    await settle();

    // Desktop Enter sends and Shift+Enter does not; Ctrl+Enter and Cmd+Enter also send; Stop shows (Esc).
    assert.equal(input.getAttribute('enterkeyhint'), null);
    assert.equal(doc.querySelector('.chat-stop-btn').textContent, 'Stop (Esc)');
    assert.match(input.placeholder, /^Message grow-s… Enter sends · Shift\+Enter newline$/);
    input.value = 'desk\nline';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    const shEnter = new w.KeyboardEvent('keydown', { key: 'Enter', shiftKey: true, bubbles: true, cancelable: true });
    input.dispatchEvent(shEnter);
    await settle();
    assert.equal(sent.length, 1, 'Shift+Enter on desktop must not send');
    const cmdEnter = new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true, cancelable: true });
    input.dispatchEvent(cmdEnter);
    await settle();
    await settle();
    assert.equal(sent.length, 2, 'Cmd+Enter on desktop sends');
  } finally {
    page.close();
  }
});

// Bug it catches (#4553): touch screens (pointer: coarse) submitted on Enter with no way to type a
// newline, showed jargon ("native keyboard", "ignore-size", "Stop (Esc)"), and used 12.5px text.
test('touch screen Enter inserts newline, Send/Ctrl+Enter/Cmd+Enter send, plain words show, and CSS sets 16px', async () => {
  const sent = [];
  const session = sessionRow({ id: 'ct-touch', cli: 'claude', label: 'a-very-long-session-name-for-phone', agentState: 'working' });
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeInteractiveChatRouter({
      sessions: [session],
      chatReplies: [{ source: 'claude', paneId: '%8', cursor: 'c1', reset: false, events: [] }],
      onSend: (_url, body) => {
        sent.push(body);
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%8' });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.matchMedia = (q) => ({
        matches: /\(pointer:\s*coarse\)/.test(q),
        media: q,
        addEventListener() {},
        removeEventListener() {},
      });
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-touch"]').click();
    await settle();
    await settle();

    const input = doc.querySelector('.chat-input');
    assert.equal(input.getAttribute('enterkeyhint'), 'enter', 'touch keyboard shows return key');
    assert.equal(input.placeholder, 'Message a-very-long-session-name-for-phone');
    assert.equal(doc.querySelector('.chat-stop-btn').textContent, 'Stop');
    assert.equal(doc.querySelector('.chat-passive-note').textContent, 'View only size: your desktop keeps its own size');
    const chatText = doc.querySelector('.pane-chat').textContent;
    assert.doesNotMatch(chatText, /native keyboard|ignore-size/i);
    assert.doesNotMatch(input.placeholder, /native keyboard|ignore-size/i);

    // Working session: Queue button queues via Send/Queue click, not plain Enter.
    input.value = 'first\nsecond';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    const plainEnter = new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true });
    input.dispatchEvent(plainEnter);
    await settle();
    assert.equal(plainEnter.defaultPrevented, false, 'touch Enter must keep native newline');
    assert.equal(doc.querySelector('.chat-queue').hidden, true, 'touch Enter must not queue or send');
    assert.equal(sent.length, 0);

    // Switch session idle so we can verify Send button + Ctrl+Enter + Cmd+Enter send immediately.
    session.agentState = 'idle';
    page.sockets[0].open();
    page.adapters[0].emitProgramStatus({ state: 'idle', label: 'done' });
    await settle();

    const idleEnter = new w.KeyboardEvent('keydown', { key: 'Enter', bubbles: true, cancelable: true });
    input.dispatchEvent(idleEnter);
    await settle();
    assert.equal(idleEnter.defaultPrevented, false, 'touch Enter sends nothing when idle');
    assert.equal(sent.length, 0);

    doc.querySelector('.chat-submit-btn').click();
    await settle();
    await settle();
    assert.deepEqual(sent, [{ text: 'first\nsecond', attachments: [], paneId: '%8' }]);

    // Emit a newer idle state (working -> idle) so Ctrl+Enter sends instead of queuing.
    page.adapters[0].emitProgramStatus({ state: 'working', label: 'working' });
    page.adapters[0].emitProgramStatus({ state: 'idle', label: 'done' });
    await settle();

    // Ctrl+Enter sends on touch even with IME guard intact.
    input.value = 'ctrl\nmsg';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    input.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, isComposing: true, bubbles: true, cancelable: true }));
    await settle();
    assert.equal(sent.length, 1, 'IME Ctrl+Enter must not send');
    const ctrlEnter = new w.KeyboardEvent('keydown', { key: 'Enter', ctrlKey: true, bubbles: true, cancelable: true });
    input.dispatchEvent(ctrlEnter);
    await settle();
    await settle();
    assert.equal(ctrlEnter.defaultPrevented, true);
    assert.deepEqual(sent[1], { text: 'ctrl\nmsg', attachments: [], paneId: '%8' });

    // Emit a newer idle state (working -> idle) so Cmd+Enter sends instead of queuing.
    page.adapters[0].emitProgramStatus({ state: 'working', label: 'working' });
    page.adapters[0].emitProgramStatus({ state: 'idle', label: 'done' });
    await settle();

    // Cmd+Enter also sends on touch.
    input.value = 'cmd\nmsg';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    const metaEnter = new w.KeyboardEvent('keydown', { key: 'Enter', metaKey: true, bubbles: true, cancelable: true });
    input.dispatchEvent(metaEnter);
    await settle();
    await settle();
    assert.equal(metaEnter.defaultPrevented, true);
    assert.deepEqual(sent[2], { text: 'cmd\nmsg', attachments: [], paneId: '%8' });

    // CSS gives .chat-input max(16px, scaled) inside @media (pointer: coarse) after its base rule, plus ellipsis placeholder.
    const css = readDash('terminal.css');
    const baseIdx = css.indexOf('.chat-input {');
    const coarseMatch = css.slice(baseIdx).match(/@media\s*\(pointer:\s*coarse\)\s*\{[^}]*\.chat-input\s*\{[^}]*font-size:\s*max\(16px,\s*calc\(12\.5px\s*\*\s*var\(--chat-font-scale,\s*1\)\)\)/);
    assert.ok(coarseMatch, 'terminal.css must set .chat-input font-size: max(16px, calc(12.5px * var(--chat-font-scale, 1))) under @media (pointer: coarse) after the base rule');
    assert.match(css, /\.chat-input\[data-empty="1"\]::before,\s*\.chat-queue-input\[data-empty="1"\]::before\s*\{[^}]*content:\s*attr\(data-placeholder\)[^}]*text-overflow:\s*ellipsis/s);
  } finally {
    page.close();
  }
});

// Bug it catches (main-red #4553 / #3930 D2): removing the duplicate visualViewport listener from
// terminal-chat.js must still resize open Chat composers immediately on standalone visualViewport resize.
test('standalone visualViewport resize resizes open Chat composer through the single viewport listener', async () => {
  let vv;
  const session = sessionRow({ id: 'ct-vv-chat', cli: 'claude', label: 'vv-chat', agentState: 'idle' });
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeInteractiveChatRouter({
      sessions: [session],
      chatReplies: [{ source: 'claude', paneId: '%9', cursor: 'c1', reset: false, events: [{ id: 'u1', kind: 'user', text: 'hi' }] }],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      Object.defineProperty(w, 'innerHeight', { configurable: true, writable: true, value: 800 });
      vv = makeFakeVisualViewport(w, { height: 800 });
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-vv-chat"]').click();
    await settle();
    await settle();

    assert.equal(vv.counts.resize, 1, 'standalone /terminal must attach exactly one visualViewport resize listener');

    const input = doc.querySelector('.chat-input');
    const origGetCS = w.getComputedStyle.bind(w);
    w.getComputedStyle = (el) => {
      if (el === input) {
        return { lineHeight: '20px', fontSize: '16px', paddingTop: '0px', paddingBottom: '0px', borderTopWidth: '0px', borderBottomWidth: '0px', boxSizing: 'border-box' };
      }
      return origGetCS(el);
    };
    Object.defineProperty(input, 'scrollHeight', { configurable: true, get: () => 400 });
    input.value = Array.from({ length: 20 }, (_, i) => `line ${i + 1}`).join('\n');
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(input.style.height, '160px');

    // Pinch-zoom (scale > 1.01) is ignored.
    vv.scale = 1.5;
    vv.height = 300;
    vv.emit('resize');
    assert.equal(input.style.height, '160px', 'pinch-zoom must not resize the Chat composer');

    // Soft-keyboard shrink without a window resize immediately caps the composer at 40% of vv.height (300 * 0.4 = 120px).
    vv.scale = 1;
    vv.height = 300;
    vv.emit('resize');
    assert.equal(input.style.height, '120px', 'standalone visualViewport resize must cap open Chat composer immediately');
    assert.equal(input.style.overflowY, 'auto');

    w.dispatchEvent(new w.Event('pagehide'));
    assert.equal(vv.counts.resize, 0, 'pagehide must remove the single visualViewport resize listener');
  } finally {
    page.close();
  }
});

test('Chat plain messages ask for none of the diagram, code or math libraries', async () => {
  // Bug it catches (#4554): eagerly loading mermaid, highlight.js, or KaTeX on /terminal load or plain text.
  const session = sessionRow({ id: 'ct-plain', chatSupported: true });
  const events = [
    { id: 'u1', kind: 'user', text: 'It costs $5 or $6 and `$HOME` is plain.' },
    { id: 'a1', kind: 'assistant', text: 'No diagrams, fenced code, or formulas here.' },
  ];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({ sessions: [session], chatReplies: [{ cursor: 'c1', reset: false, events }] }),
    setup: (w) => {
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { doc, calls } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-plain"]').click();
    await settle();
    await settle();
    assert.equal(calls.some((c) => /\/vendor\/(mermaid|highlight|katex)\//.test(String(c.url))), false);
    assert.equal(doc.querySelectorAll('script[src*="/vendor/mermaid/"],script[src*="/vendor/highlight/"],script[src*="/vendor/katex/"]').length, 0);
    assert.equal(doc.querySelectorAll('link[href*="/vendor/katex/"]').length, 0);
    assert.match(doc.querySelector('.chat-stream').textContent, /It costs \$5 or \$6/);
    assert.equal(doc.querySelector('.chat-stream .chat-inline-code').textContent, '$HOME');
    assert.equal(doc.querySelectorAll('.chat-math').length, 0);
  } finally {
    page.close();
  }
});

test('Chat draws mermaid/termaid in sandboxed iframes, toggles Source, reports errors, and blocks >50k or forged payloads', async () => {
  // Bug it catches (#4554): missing allow-scripts-only sandbox, leaking allow-same-origin, trusting extra postMessage
  // fields, failing to toggle Source, missing failure message, or sending >50k diagrams to Mermaid.
  const session = sessionRow({ id: 'ct-diag', chatSupported: true });
  const big = 'A-->B\n'.repeat(8400); // > 50,000 chars
  const events = [
    {
      id: 'a1',
      kind: 'assistant',
      rev: 1,
      text: [
        '```mermaid',
        'graph LR; A["<img src=x onerror=alert(1)>"]-->B;',
        '```',
        '',
        '```mermaid',
        'not valid mermaid',
        '```',
        '',
        '```mermaid',
        big,
        '```',
      ].join('\n'),
    },
    {
      id: 'u1',
      kind: 'user',
      rev: 1,
      text: '```termaid\nflowchart TD; X-->Y;\n```',
    },
  ];
  let mermaidFetches = 0;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts, calls) => {
      if (String(url) === '/vendor/mermaid/mermaid.min.js') {
        mermaidFetches += 1;
        return Promise.resolve({ ok: true, status: 200, text: async () => '/* mermaid stub */' });
      }
      return makeChatRouter({ sessions: [session], chatReplies: [{ cursor: 'c1', reset: false, events }] })(url, opts, calls);
    },
    setup: (w) => {
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({
        viewMode: 'chat', palette: 'light', contrast: 'enhanced',
      }));
    },
  });
  try {
    const { w, doc } = page;
    doc.documentElement.dataset.theme = 'dark';
    doc.querySelector('#srail-list .sitem[data-session-id="ct-diag"]').click();
    await settle();
    await settle();
    await settle();

    // Library fetched once even with multiple diagrams (and user bubble termaid).
    assert.equal(mermaidFetches, 1);

    const blocks = [...doc.querySelectorAll('.chat-diagram')];
    assert.equal(blocks.length, 4);
    const [okBlock, errBlock, bigBlock, userBlock] = blocks;

    // >50,000 chars stays as text with no iframe and no Source button.
    assert.equal(bigBlock.querySelector('iframe'), null);
    assert.equal(bigBlock.querySelector('.chat-source-btn'), null);

    // Eligible diagrams create sandbox="allow-scripts" ONLY iframes with strict no-network CSP.
    for (const blk of [okBlock, errBlock, userBlock]) {
      const fr = blk.querySelector('iframe.chat-diagram-frame');
      assert.ok(fr, 'eligible diagram must create iframe');
      assert.equal(fr.getAttribute('sandbox'), 'allow-scripts');
      assert.equal(fr.getAttribute('sandbox').includes('allow-same-origin'), false);
      assert.match(fr.srcdoc, /default-src 'none'/);
      assert.match(fr.srcdoc, /connect-src 'none'/);
      assert.match(fr.srcdoc, /securityLevel:"strict"/);
      assert.equal(blk.querySelector('.chat-diagram-badge'), null);
    }

    // Bug it catches (#4554): tall inline diagram clipped because #out vertical padding was not subtracted from SVG max-height.
    const okFrameDoc = new w.DOMParser().parseFromString(okBlock.querySelector('iframe.chat-diagram-frame').srcdoc, 'text/html');
    const okStyle = okFrameDoc.querySelector('style').textContent;
    const outRule = okStyle.match(/#out\{([^}]+)\}/);
    const padMatch = outRule && outRule[1].match(/padding:(\d+(?:\.\d+)?)px/);
    const inlineSvgRule = okStyle.match(/body\.mode-inline\s+#out\s+svg\{([^}]+)\}/);
    const maxHMatch = inlineSvgRule && inlineSvgRule[1].match(/max-height:(\d+(?:\.\d+)?)px/);
    assert.ok(padMatch, '#out must declare pixel padding in the diagram frame document');
    assert.ok(maxHMatch, 'body.mode-inline #out svg must declare pixel max-height in the diagram frame document');
    const padY = Number(padMatch[1]) * 2;
    const svgMaxH = Number(maxHMatch[1]);
    assert.ok(
      svgMaxH + padY <= 480,
      `inline SVG max-height (${svgMaxH}px) + #out vertical padding (${padY}px) must be at most 480px`,
    );

    // No <img> element injected into the parent page from the diagram label.
    assert.equal(doc.querySelectorAll('.chat-stream img[onerror]').length, 0);

    // Simulate frame reply with forged extra field (svg): parent must ignore it.
    const okFrame = okBlock.querySelector('iframe.chat-diagram-frame');
    const okId = okFrame.dataset.diagramId;
    w.dispatchEvent(new w.MessageEvent('message', {
      source: okFrame.contentWindow,
      data: { type: 'diagram-result', id: okId, ok: true, height: 180, svg: '<img src=x onerror=alert(1)>' },
    }));
    assert.equal(okBlock.dataset.diagramState, undefined, 'extra fields in postMessage must be rejected');

    // Valid height+ok reply swaps drawing in and enables Source toggle.
    w.dispatchEvent(new w.MessageEvent('message', {
      source: okFrame.contentWindow,
      data: { type: 'diagram-result', id: okId, ok: true, height: 180 },
    }));
    assert.equal(okBlock.dataset.diagramState, 'drawn');
    assert.equal(okBlock.querySelector('.chat-diagram-stage').hidden, false);
    assert.equal(okBlock.querySelector('.chat-diagram-src').hidden, true);
    assert.equal(okFrame.style.height, '180px');

    const srcBtn = okBlock.querySelector('.chat-source-btn');
    assert.equal(srcBtn.hidden, false);
    assert.equal(srcBtn.textContent, 'Source');
    srcBtn.click();
    assert.equal(okBlock.querySelector('.chat-diagram-stage').hidden, true);
    assert.equal(okBlock.querySelector('.chat-diagram-src').hidden, false);
    assert.equal(srcBtn.getAttribute('aria-pressed'), 'true');
    srcBtn.click();
    assert.equal(okBlock.querySelector('.chat-diagram-stage').hidden, false);
    assert.equal(okBlock.querySelector('.chat-diagram-src').hidden, true);
    assert.equal(srcBtn.getAttribute('aria-pressed'), 'false');

    // Tapping diagram opens lightbox in sandboxed diagram mode.
    okBlock.querySelector('.chat-diagram-open').click();
    const lb = doc.getElementById('chat-lightbox');
    assert.equal(lb.hidden, false);
    assert.equal(doc.getElementById('chat-lightbox-img').hidden, true);
    const lbFrame = doc.querySelector('#chat-lightbox-diagram iframe');
    assert.ok(lbFrame);
    assert.equal(lbFrame.getAttribute('sandbox'), 'allow-scripts');
    doc.getElementById('chat-lightbox-close').click();
    assert.equal(lb.hidden, true);

    // Bug it catches (#4554 E2, #4641): scrolling up left stream.dataset.tailFollow at '1', so diagram swaps
    // above the viewport skipped anchoring compensation and the view jumped.
    const stream = doc.querySelector('.pane[data-session-id="ct-diag"] .chat-stream');
    const inner = stream.querySelector('.chat-stream-inner');
    let st = 800;
    Object.defineProperties(stream, {
      scrollHeight: { configurable: true, get: () => 1000 },
      clientHeight: { configurable: true, get: () => 200 },
      scrollTop: { configurable: true, get: () => st, set: (v) => { st = v; } },
    });
    stream.getBoundingClientRect = () => ({ top: 100, bottom: 300, height: 200 });
    const msgEl = [...inner.children].find((el) => el.dataset && el.dataset.evId);
    assert.ok(msgEl, 'expected message element with data-ev-id');
    let msgOffset = 40;
    msgEl.getBoundingClientRect = () => ({ top: 100 + msgOffset, bottom: 100 + msgOffset + 120, height: 120 });
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '1');
    userWheelUp(w, stream);
    st = 300;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '0', 'scrolling up must clear stream.dataset.tailFollow');
    const userFrame = userBlock.querySelector('iframe.chat-diagram-frame');
    msgOffset = 220;
    w.dispatchEvent(new w.MessageEvent('message', {
      source: userFrame.contentWindow,
      data: { type: 'diagram-result', id: userFrame.dataset.diagramId, ok: true, height: 180 },
    }));
    assert.equal(st, 480, 'diagram swap above viewport after scrolling up must keep first visible message anchored');

    // Failure reply keeps source text visible and shows quiet line.
    const errFrame = errBlock.querySelector('iframe.chat-diagram-frame');
    w.dispatchEvent(new w.MessageEvent('message', {
      source: errFrame.contentWindow,
      data: { type: 'diagram-result', id: errFrame.dataset.diagramId, ok: false, height: 0 },
    }));
    assert.equal(errBlock.dataset.diagramState, 'error');
    assert.equal(errBlock.querySelector('.chat-diagram-stage').hidden, true);
    assert.equal(errBlock.querySelector('.chat-diagram-src').hidden, false);
    assert.equal(errBlock.querySelector('.chat-diagram-err').hidden, false);
    assert.equal(errBlock.querySelector('.chat-diagram-err').textContent, 'Could not draw this diagram');

    // Display used to leave Chat and its diagrams on the Board colors, even with saved overrides.
    const style = doc.createElement('style');
    style.textContent = readDash('terminal.css');
    doc.head.append(style);
    const chat = okFrame.closest('.pane-chat');
    const boardBackground = () => w.getComputedStyle(doc.documentElement).getPropertyValue('--chrome-bg');
    const light = w.getComputedStyle(chat).getPropertyValue('--chrome-bg');
    assert.notEqual(light, boardBackground());
    assert.ok(chat.hasAttribute('data-chat-enhanced'));
    assert.match(okFrame.srcdoc, /name="color-scheme" content="light"/);
    const renders = [];
    okFrame.contentWindow.postMessage = (msg) => renders.push(msg);
    okFrame.dispatchEvent(new w.Event('load'));
    doc.documentElement.dataset.theme = 'light';
    doc.getElementById('btn-display').click();
    doc.querySelector('#display-popover [data-palette="dark"]').click();
    doc.querySelector('#display-popover [data-contrast="standard"]').click();
    await settle();
    assert.equal(doc.documentElement.dataset.theme, 'light');
    assert.equal(chat.hasAttribute('data-chat-enhanced'), false);
    assert.equal(renders.at(-1).theme, 'dark');
    assert.notEqual(renders.at(-1).themeVars.background, boardBackground());
    doc.querySelector('#display-popover [data-palette="follow"]').click();
    await settle();
    assert.equal(chat.hasAttribute('data-chat-palette'), false);
    assert.equal(renders.at(-1).theme, 'light');
    assert.equal(renders.at(-1).themeVars.background, light);
    doc.documentElement.dataset.theme = 'dark';
    await settle();
    assert.equal(renders.at(-1).theme, 'dark');
  } finally {
    page.close();
  }
});

test('Chat colors known code fences safely, preserves exact Copy code, skips unknown/oversized, sets math, and keeps unclosed/unchanged messages stable', async () => {
  // Bug it catches (#4554): missing highlight.js coloring or KaTeX math, guessing unknown languages, coloring >2k lines,
  // leaking <img onerror=...> from code/math, parsing unclosed streaming fences/math, or redrawing unchanged messages.
  const copied = [];
  const pySrc = 'def add(a, b):\n    # <img src=x onerror=alert(1)>\n    return a + b';
  const longPy = Array.from({ length: 2001 }, (_, i) => `x${i} = ${i}`).join('\n');
  const events1 = [
    {
      id: 'a1',
      kind: 'assistant',
      rev: 1,
      text: [
        '```python',
        pySrc,
        '```',
        '',
        '```nosuchlang',
        'foo = 1',
        '```',
        '',
        '```python',
        longPy,
        '```',
        '',
        '```diff',
        '-old',
        '+new',
        '```',
        '',
        '$$x^2$$',
        '',
        '\\[y^2\\]',
        '',
        '```math',
        '\\frac{a}{b}',
        '```',
        '',
        'Inline \\(x^2\\) and bad \\(\\notacommand\\) and XSS \\(<img src=x onerror=alert(1)>\\).',
        '',
        'Prices $5 or $6 and code `$HOME` and `\\(x\\)`.',
      ].join('\n'),
    },
    {
      id: 'a2',
      kind: 'assistant',
      rev: 1,
      text: '```python\ndef partial():\n    return 1\n\n$$x + 1',
    },
  ];
  const events2 = [
    {
      id: 'a3',
      kind: 'assistant',
      rev: 1,
      text: 'A later message.',
    },
  ];
  let replyIdx = 0;
  const replies = [
    { cursor: 'c1', reset: false, events: events1 },
    { cursor: 'c2', reset: false, events: events2 },
  ];
  const session = sessionRow({ id: 'ct-rich', chatSupported: true });
  const page = await bootTerminalPage({
    width: 1280,
    clipboard: { writeText: async (t) => { copied.push(t); } },
    fetchHandler: (url, opts, calls) => {
      if (String(url).includes('/chat?')) {
        const r = replies[Math.min(replyIdx, replies.length - 1)];
        replyIdx += 1;
        return Promise.resolve({ ok: true, status: 200, json: async () => r });
      }
      return makeChatRouter({ sessions: [session] })(url, opts, calls);
    },
    setup: (w) => {
      // Load real vendored highlight.min.js and katex.min.js so assertions test real library output.
      w.eval(readDash('vendor/highlight/highlight.min.js'));
      w.eval(readDash('vendor/katex/katex.min.js'));
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-rich"]').click();
    await settle();
    await settle();
    await settle();

    // Known python fence gets colored spans, exact text, exact Copy code, zero injected <img>.
    const pyBlocks = [...doc.querySelectorAll('.chat-code[data-lang="python"]')];
    assert.equal(pyBlocks.length, 3);
    const [pyOk, pyLong, pyOpen] = pyBlocks;
    assert.ok(pyOk.querySelectorAll('span.hljs-keyword').length >= 2, 'python fence must highlight keywords');
    assert.equal(pyOk.querySelector('code').textContent, pySrc);
    pyOk.querySelector('.chat-copy-btn').click();
    await settle();
    assert.deepEqual(copied, [pySrc]);

    // Unknown language stays plain with no hljs spans.
    const unkBlock = doc.querySelector('.chat-code[data-lang="nosuchlang"]');
    assert.equal(unkBlock.querySelectorAll('[class^="hljs-"]').length, 0);

    // >2,000 lines stays plain.
    assert.equal(pyLong.querySelectorAll('[class^="hljs-"]').length, 0);
    assert.equal(pyLong.querySelector('code').dataset.hlDone, 'skip');

    // Diff keeps its present diff look.
    assert.ok(doc.querySelector('.chat-code[data-lang="diff"] .chat-diff-add'));
    assert.ok(doc.querySelector('.chat-code[data-lang="diff"] .chat-diff-del'));

    // Unclosed streaming fence and unclosed $$ stay plain text.
    assert.equal(pyOpen.dataset.open, '1');
    assert.equal(pyOpen.querySelectorAll('[class^="hljs-"]').length, 0);
    assert.match(pyOpen.closest('.chat-abubble').textContent, /\$\$x \+ 1/);

    // Formulas render via KaTeX; invalid math falls back to source text; prices/shell vars unchanged.
    const displayMaths = [...doc.querySelectorAll('.chat-math-display')];
    assert.equal(displayMaths.length, 3);
    for (const dm of displayMaths) {
      assert.ok(dm.querySelector('.katex'), 'display math must render .katex DOM');
    }
    const inlineMaths = [...doc.querySelectorAll('.chat-math-inline')];
    assert.equal(inlineMaths.length, 3);
    assert.ok(inlineMaths[0].querySelector('.katex'), 'inline \\(x^2\\) must render .katex DOM');
    assert.equal(inlineMaths[1].classList.contains('chat-math-err'), true, 'invalid math must show error fallback');
    assert.equal(inlineMaths[1].textContent, '\\(\\notacommand\\)');
    assert.equal(doc.querySelectorAll('.chat-stream img[onerror]').length, 0, 'XSS payload must not create <img onerror>');
    assert.match(doc.querySelector('.chat-stream').textContent, /Prices \$5 or \$6/);
    const inlineCodes = [...doc.querySelectorAll('.chat-inline-code')].map((el) => el.textContent);
    assert.ok(inlineCodes.includes('$HOME'));
    assert.ok(inlineCodes.includes('\\(x\\)'));

    // Wait: confirm unchanged message DOM node is reused when a new message arrives on next poll.
    const a1Before = doc.querySelector('.ct-a[data-group-key="a:a1"]');
    assert.ok(a1Before);
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    await settle();
    await settle();
    const a1After = doc.querySelector('.ct-a[data-group-key="a:a1"]');
    assert.equal(a1After, a1Before, 'unchanged message must keep its exact DOM node across polls');
    assert.ok(doc.querySelector('.ct-a[data-group-key="a:a3"]'));
  } finally {
    page.close();
  }
});

// Bug it catches (#4565): Display font size stopped at 11 px and never scaled Chat text or composer height.
test('Display font size reaches 8 px, persists on reload, scales Chat via --chat-font-scale, and keeps tail-follow pinned', async () => {
  const session = sessionRow({ id: 'ct-font', chatSupported: true });
  const events = [
    { id: 'u1', kind: 'user', text: 'first line' },
    { id: 'a1', kind: 'assistant', text: 'reply line' },
  ];
  const makePage = (savedPrefs) => bootTerminalPage({
    width: 390,
    fetchHandler: makeChatRouter({ sessions: [session], chatReplies: [{ cursor: 'c1', reset: false, events }] }),
    setup: (w) => {
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify(savedPrefs));
    },
  });

  const page = await makePage({ viewMode: 'chat' });
  try {
    const { w, doc } = page;
    const shell = doc.getElementById('term-shell');
    assert.equal(shell.style.getPropertyValue('--chat-font-scale'), '1');

    doc.querySelector('#srail-list .sitem[data-session-id="ct-font"]').click();
    await settle();
    await settle();

    const stream = doc.querySelector('.chat-stream');
    let scrollH = 600;
    Object.defineProperty(stream, 'scrollHeight', { configurable: true, get: () => scrollH });
    Object.defineProperty(stream, 'clientHeight', { configurable: true, get: () => 200 });
    stream.scrollTop = 400;

    // Step down from phone default 12 px to 8 px; button disables at 8 px.
    doc.getElementById('btn-display').click();
    const dec = doc.getElementById('btn-display-font-dec');
    const inc = doc.getElementById('btn-display-font-inc');
    const reset = doc.getElementById('btn-display-font-reset');
    const val = doc.getElementById('display-font-val');
    for (let i = 0; i < 4; i += 1) dec.click();
    assert.equal(val.textContent, '8 px');
    assert.equal(dec.disabled, true);
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).fontSize, 8);
    assert.equal(shell.style.getPropertyValue('--chat-font-scale'), String(Number((8 / 12).toFixed(4))));

    // While tailFollow is true, font size change keeps stream scrolled to bottom.
    scrollH = 720;
    inc.click();
    assert.equal(val.textContent, '9 px');
    assert.equal(stream.scrollTop, 720);

    // While scrolled up (tailFollow false), font size change does not jump to bottom.
    userWheelUp(w, stream);
    stream.scrollTop = 100;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '0');
    inc.click();
    assert.equal(stream.scrollTop, 100);

    // Cmd+- clamps at 8 px, and Reset restores default (scale 1).
    const input = doc.querySelector('.chat-input');
    input.focus();
    for (let i = 0; i < 5; i += 1) {
      input.dispatchEvent(new w.KeyboardEvent('keydown', { key: '-', metaKey: true, bubbles: true, cancelable: true }));
    }
    assert.equal(val.textContent, '8 px');
    assert.equal(shell.style.getPropertyValue('--chat-font-scale'), String(Number((8 / 12).toFixed(4))));

    // Unevaluated calc()/max() from getComputedStyle falls back to scaled font size (not unscaled 12.5 px).
    const origGetCS = w.getComputedStyle.bind(w);
    w.getComputedStyle = (el) => (el === input
      ? { lineHeight: 'normal', fontSize: 'calc(12.5px * var(--chat-font-scale, 1))', paddingTop: '0px', paddingBottom: '0px', borderTopWidth: '0px', borderBottomWidth: '0px', boxSizing: 'border-box' }
      : origGetCS(el));
    Object.defineProperty(input, 'scrollHeight', { configurable: true, get: () => 220 });
    input.value = 'a\nb\nc\nd\ne\nf\ng\nh\ni';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    const scaledLine = 12.5 * Number((8 / 12).toFixed(4)) * 1.4;
    assert.equal(input.style.height, `${Math.round(Math.ceil(8 * scaledLine))}px`);

    reset.click();
    assert.equal(val.textContent, '12 px');
    assert.equal(JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1')).fontSize, null);
    assert.equal(shell.style.getPropertyValue('--chat-font-scale'), '1');

    // Cmd+0 also resets to 1 after zooming up.
    inc.click();
    assert.equal(shell.style.getPropertyValue('--chat-font-scale'), String(Number((13 / 12).toFixed(4))));
    input.focus();
    input.dispatchEvent(new w.KeyboardEvent('keydown', { key: '0', metaKey: true, bubbles: true, cancelable: true }));
    assert.equal(shell.style.getPropertyValue('--chat-font-scale'), '1');
  } finally {
    page.close();
  }

  // Reload keeps saved 8 px and applies --chat-font-scale immediately.
  const reloaded = await makePage({ viewMode: 'chat', fontSize: 8 });
  try {
    assert.equal(reloaded.doc.getElementById('term-shell').style.getPropertyValue('--chat-font-scale'), String(Number((8 / 12).toFixed(4))));
    assert.equal(reloaded.doc.getElementById('display-font-val').textContent, '8 px');
    assert.equal(reloaded.doc.getElementById('btn-display-font-dec').disabled, true);
  } finally {
    reloaded.close();
  }

  // CSS contract: no browser layout in jsdom, so check conversation font rules directly.
  const css = readDash('terminal.css');
  assert.match(css, /\.shell-app\s*\{[^}]*--chat-font-scale:\s*1;/);
  const mustScale = [
    '.pane-chat', '.chat-input', '.chat-empty', '.chat-empty-title', '.chat-empty-sub',
    '.chat-inline-code', '.chat-table', '.chat-code', '.chat-code-pre', '.chat-fold',
    '.chat-thinking-text', '.chat-tool-out', '.chat-tool-target', '.chat-diff-stats', '.chat-diff',
    '.chat-thumb', '.chat-img-card', '.chat-img-hint', '.chat-img-err', '.chat-run-sum', '.chat-step-sum',
    '.chat-run-meta', '.chat-step-meta',
    '.chat-step > pre', '.chat-meta', '.chat-prompt-title', '.chat-prompt-meta',
    '.chat-prompt-muted', '.chat-prompt-body', '.chat-prompt-cmd', '.chat-prompt-opt',
    '.chat-prompt-num', '.chat-prompt-opt-desc', '.chat-prompt-other',
  ];
  for (const sel of mustScale) {
    const escaped = sel.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const matches = [...css.matchAll(new RegExp(`(^|[,\\s])${escaped}(?:\\s*,[^\\{]*)?\\s*\\{([^}]*)\\}`, 'gm'))];
    const hasScaled = matches.some((m) => /font-size:\s*calc\(\d+(?:\.\d+)?px\s*\*\s*var\(--chat-font-scale,\s*1\)\)/.test(m[2]));
    assert.ok(hasScaled, `expected ${sel} to scale font-size by --chat-font-scale`);
  }
  const diagIdx = css.indexOf('.chat-code,\n.chat-diagram {');
  assert.ok(diagIdx >= 0, 'diagram base rule must stay fixed');
  assert.doesNotMatch(css.slice(diagIdx, css.indexOf('}', diagIdx)), /--chat-font-scale/);
  const diagSrcIdx = css.indexOf('.chat-code-pre,\n.chat-diagram-src {');
  assert.ok(diagSrcIdx >= 0, 'diagram source base rule must stay fixed');
  assert.doesNotMatch(css.slice(diagSrcIdx, css.indexOf('}', diagSrcIdx)), /--chat-font-scale/);
});

// Bug it catches (#4569): without text-size-adjust: 100% on the root, iOS Safari inflates some text blocks
// (paragraphs) more than others (lists) in Chat, on the Board, and on Pulse.
// Stylesheet text check: jsdom has no mobile text-inflation engine and drops vendor-prefixed properties.
test('terminal.css, ct-base.css, and units.css set -webkit-text-size-adjust and text-size-adjust to 100% on :root', () => {
  const rootProps = (raw) => {
    const css = raw.replace(/\/\*[\s\S]*?\*\//g, '');
    const out = new Map();
    let depth = 0, i = 0;
    while (i < css.length) {
      const open = css.indexOf('{', i);
      const close = css.indexOf('}', i);
      if (close !== -1 && (open === -1 || close < open)) {
        depth = Math.max(0, depth - 1);
        i = close + 1;
        continue;
      }
      if (open === -1) break;
      const sel = css.slice(i, open).trim();
      const end = css.indexOf('}', open + 1);
      if (depth === 0 && sel === ':root' && end !== -1) {
        for (const decl of css.slice(open + 1, end).split(';')) {
          const idx = decl.indexOf(':');
          if (idx > 0) out.set(decl.slice(0, idx).trim().toLowerCase(), decl.slice(idx + 1).trim());
        }
        i = end + 1;
        continue;
      }
      depth += 1;
      i = open + 1;
    }
    return out;
  };
  for (const file of ['terminal.css', 'ct-base.css', 'units.css']) {
    const props = rootProps(readDash(file));
    assert.equal(props.get('-webkit-text-size-adjust'), '100%', `${file} :root must set -webkit-text-size-adjust: 100%`);
    assert.equal(props.get('text-size-adjust'), '100%', `${file} :root must set text-size-adjust: 100%`);
  }
});

// Bug it catches (#4567 D1): Send waited for the server and transcript poll before showing a bubble,
// locked the composer while sending, duplicated bubbles on arrival, or matched an older identical message.
test('Send shows a dimmed bubble before the server replies, polls every 0.5 s (max 20), and swaps in place without duplicates', async () => {
  let timers;
  let resolveSend;
  let sendCount = 0;
  let pollN = 0;
  let transcriptEvents = [{ id: 'u0', kind: 'user', rev: 1, text: 'ok' }];
  let emitNext = [];
  const sessions = [sessionRow({ id: 'ct-opt', cli: 'claude', label: 'opt', agentState: 'idle' })];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [() => {
        pollN += 1;
        if (pollN === 1) return jsonResp({ source: 'claude', paneId: '%1', cursor: 'c1', reset: false, events: transcriptEvents });
        const out = emitNext;
        emitNext = [];
        return jsonResp({ source: 'claude', paneId: '%1', cursor: `c${pollN}`, reset: false, events: out });
      }],
      onSend: () => {
        sendCount += 1;
        return new Promise((res) => { resolveSend = res; });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-opt"]').click();
    await settle();
    await settle();

    // Send "ok" (same text as prior u0) with a staged attachment while server reply is deferred.
    const input = doc.querySelector('.chat-input');
    input.value = 'ok';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();

    // Pending bubble appears immediately before server answers; composer is cleared and still enabled.
    assert.equal(sendCount, 1);
    assert.equal(input.value, '', 'composer must clear immediately on Send');
    assert.equal(input.disabled, false, 'composer must stay writable while send is in flight');
    let bubbles = [...doc.querySelectorAll('.chat-ububble')];
    assert.equal(bubbles.length, 2, 'prior u0 plus new pending bubble');
    assert.equal(bubbles[1].classList.contains('chat-ububble-pending'), true);
    assert.equal(bubbles[1].getAttribute('aria-busy'), 'true');
    assert.match(bubbles[1].textContent, /ok/);

    // Server accepts send -> fast polling starts at 500 ms until message arrives.
    resolveSend(jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' }));
    await settle();
    await settle();

    // Poll with empty events keeps pending bubble and schedules 500 ms polls (capped at 20).
    let fastPolls = 0;
    for (let i = 0; i < 24; i += 1) {
      const pending = timers.timers
        .filter((t) => !t.cleared && !t.ran)
        .sort((a, b) => a.ms - b.ms)[0];
      if (!pending) break;
      if (pending.ms === 500) fastPolls += 1;
      timers.flush(pending.ms);
      await settle();
      await settle();
    }
    assert.equal(fastPolls, 20, 'fast polling must cap at 20 polls (10 s) when message does not arrive');
    const lastTimer = [...timers.timers].reverse().find((t) => !t.cleared && !t.ran);
    assert.equal(lastTimer.ms, 5000, 'after 20 fast polls, normal idle poll pace must resume');

    // In real time, 20 x 0.5 s fast polls plus 4 x 5 s idle polls exceeds the 10 s post-send working window.
    for (const t of timers.timers) {
      if (!t.cleared && !t.ran && t.ms === 10000) { t.ran = true; t.fn(); }
    }

    // Now the matching message arrives with CLI wrappers; it replaces the pending bubble with never two.
    emitNext = [{ id: 'u1', kind: 'user', rev: 1, text: '<system-reminder>meta</system-reminder>\nok' }];
    timers.flush(5000);
    await settle();
    await settle();
    bubbles = [...doc.querySelectorAll('.chat-ububble')];
    assert.equal(bubbles.length, 2, 'real u1 must replace pending bubble with never two');
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0);
    assert.equal(bubbles[1].closest('.ct-u').dataset.evId, 'u1');

    // E1: Sending "ok" twice before either reaches the transcript must keep the second pending bubble
    // across an empty poll after the first matches u2, and keep fast polling active until u3 arrives.
    const pendingResolvers = [];
    const origFetch = w.fetch;
    w.fetch = (url, init) => {
      if (String(url).includes('/chat/send')) {
        return new Promise((res) => { pendingResolvers.push(res); });
      }
      return origFetch(url, init);
    };
    try {
      input.value = 'ok';
      input.dispatchEvent(new w.Event('input', { bubbles: true }));
      doc.querySelector('.chat-submit-btn').click();
      input.value = 'ok';
      input.dispatchEvent(new w.Event('input', { bubbles: true }));
      doc.querySelector('.chat-submit-btn').click();
      assert.equal(doc.querySelectorAll('[data-pending-id]').length, 2, 'both identical pending sends must appear');

      pendingResolvers[0](jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' }));
      await settle();
      await settle();
      pendingResolvers[1](jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' }));
      await settle();
      await settle();

      // Poll 1 delivers u2 only: consumes u2 for the first pending send, leaving the second pending.
      emitNext = [{ id: 'u2', kind: 'user', rev: 1, text: 'ok' }];
      timers.flush(500);
      await settle();
      await settle();
      assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1, 'second pending send must remain after first matches u2');

      // Poll 2 delivers empty events: u2 must not be reused for the second pending send.
      timers.flush(500);
      await settle();
      await settle();
      assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1, 'second pending send must not reuse already-consumed u2');
      const midTimer = [...timers.timers].reverse().find((t) => !t.cleared && !t.ran);
      assert.equal(midTimer.ms, 500, 'fast polling must stay active while second pending send awaits u3');

      // Poll 3 delivers u3: replaces the second pending bubble.
      emitNext = [{ id: 'u3', kind: 'user', rev: 1, text: 'ok' }];
      timers.flush(500);
      await settle();
      await settle();
      assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0, 'u3 must replace the second pending bubble');
      assert.equal(doc.querySelectorAll('.chat-ububble').length, 4, 'transcript must show u0, u1, u2, u3 with no duplicates');
    } finally {
      w.fetch = origFetch;
    }

    // Check wrapper stripping helper directly for attachment paths and image markers.
    const norm = w.DASH_TERM_CHAT_COMPOSER.normalizeUserTextForMatch;
    assert.equal(
      norm('<system-reminder>sys</system-reminder>\nhello\n/tmp/up/a.png\n[Image #1]', [{ path: '/tmp/up/a.png' }]),
      'hello',
    );
    // Bug (#4600 D2): pending send matching missed OpenCode [Image 1] markers without '#'.
    assert.equal(
      norm('[Image 1] hello', [{ path: '/tmp/up/a.png' }]),
      'hello',
    );
    // Bug (#4600 D2-D3): user bubbles left [Image 1] or stripped [Image 2] with 1 image, and meta errors lacked is-error.
    const md = w.DASH_TERM_CHAT_MD;
    const b1 = md.renderUserBubble(doc, { id: 'u-oc1', kind: 'user', text: '[Image 1] [Image 2] look', images: [{ ref: 'o:1', mime: 'image/png', size: 10 }] });
    assert.equal(b1.querySelector('.chat-utext').textContent.trim(), '[Image 2] look');
    const b0 = md.renderUserBubble(doc, { id: 'u-oc0', kind: 'user', text: '[Image 1] literal' });
    assert.equal(b0.querySelector('.chat-utext').textContent.trim(), '[Image 1] literal');
    const errFrag = md.renderEventGroups(doc, [{ id: 'i1:0', kind: 'meta', metaType: 'error', text: 'This model is not available in your country' }]);
    const errEl = errFrag.querySelector('.chat-meta.is-error');
    assert.ok(errEl, 'error meta event must render with .chat-meta.is-error');
    assert.equal(errEl.textContent, 'This model is not available in your country');
  } finally {
    page.close();
  }
});

// Bug it catches (#4567 D2): failed send left a ghost pending bubble or dropped text/attachments
// instead of restoring them ahead of any newly typed draft.
test('failed Send removes the pending bubble, restores text before new draft and files, and shows error', async () => {
  let rejectSend;
  const sessions = [sessionRow({ id: 'ct-fail', cli: 'claude', label: 'fail', agentState: 'idle' })];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%2', cursor: 'c1', reset: false, events: [] }],
      onSend: () => new Promise((_res, rej) => { rejectSend = rej; }),
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
      w.DASH_TERM_UPLOAD = {
        MAX_UPLOAD_FILES: 20,
        stageChatFiles: async (_id, files, opts) => {
          opts.onStage(files.map((f) => ({ path: `/tmp/up/${f.name}`, name: f.name, type: f.type, size: f.size })), [], false);
        },
      };
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-fail"]').click();
    await settle();
    await settle();

    // Stage one file and send text.
    const fileInput = doc.querySelector('.chat-attach-input');
    Object.defineProperty(fileInput, 'files', { configurable: true, value: [new w.File(['x'], 'note.txt', { type: 'text/plain' })] });
    fileInput.dispatchEvent(new w.Event('change'));
    await settle();

    const input = doc.querySelector('.chat-input');
    input.value = 'First failed';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();

    // Pending bubble shows with file card while request is in flight.
    const pending = doc.querySelector('.chat-ububble-pending');
    assert.ok(pending, 'pending bubble must appear immediately');
    assert.match(pending.textContent, /note\.txt/);
    assert.equal(doc.querySelectorAll('.chat-pill').length, 0, 'staged pill clears immediately on Send');

    // User types new text while first send is still in flight.
    input.value = 'Typed next';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));

    // First send fails -> bubble goes, failed text goes before new draft on its own line, file pill returns.
    rejectSend(new Error('pane disappeared'));
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0, 'failed send must remove pending bubble');
    assert.equal(input.value, 'First failed\nTyped next', 'failed text must precede newly typed text on its own line');
    assert.equal(doc.querySelectorAll('.chat-pill').length, 1, 'failed attachment pill must return');
    assert.match(doc.querySelector('.chat-comp-err').textContent, /pane disappeared/);
    assert.equal(doc.querySelector('.chat-comp-err').hidden, false);
  } finally {
    page.close();
  }
});

// A Chat page with one idle session. answers: what each /chat/send gives, in order. say() puts events in the next poll.
async function bootSendPage(id, answers) {
  const sent = [];
  let events = [];
  let paneId = '%1';
  let timers;
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeInteractiveChatRouter({
      sessions: [sessionRow({ id, cli: 'antigravity', label: id, agentState: 'idle' })],
      chatReplies: [() => {
        const out = events;
        events = [];
        return jsonResp({ source: 'antigravity', paneId, cursor: 'c1', reset: false, events: out });
      }],
      onSend: (_url, body) => {
        sent.push(body);
        return jsonResp({ ok: true, cancelled: false, paneId: '%1', ...answers.shift() });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  const { w, doc, sockets, adapters } = page;
  const pause = async () => { await settle(); await settle(); };
  doc.querySelector(`#srail-list .sitem[data-session-id="${id}"]`).click();
  await pause();
  sockets[0].open();
  return {
    page,
    doc,
    sent,
    adapters,
    timers,
    pause,
    note: () => doc.querySelector('.chat-send-note'),
    buttons: () => [...doc.querySelectorAll('.chat-send-note button')].map((b) => b.textContent),
    queued: () => [...doc.querySelectorAll('.chat-queue-text')].map((el) => el.textContent),
    send: async (text) => {
      const input = doc.querySelector('.chat-input');
      input.value = text;
      input.dispatchEvent(new w.Event('input', { bubbles: true }));
      doc.querySelector('.chat-submit-btn').click();
      await pause();
    },
    say: async (...next) => {
      events = next;
      timers.flush(5000);
      await pause();
    },
    // The next poll finds another pane in the session.
    replacePane: async (id2) => {
      paneId = id2;
      timers.flush(5000);
      await pause();
    },
  };
}

const BOX_ID = 'a'.repeat(64);
const STILL_IN_BOX = { submitted: false, reason: 'still-in-box', boxId: BOX_ID };

// Bug it catches (#4760): Chat showed a message as sent while its text was still in the terminal's input box. Also: a
// second paste of the text, its return to the text box, and a later message pasted onto the text in the terminal.
test('a message still in the terminal input box shows Not sent; Send again sends Enter alone; the queue waits for it', async () => {
  const p = await bootSendPage('ct-stuck', [STILL_IN_BOX, STILL_IN_BOX, { submitted: true, confirmed: true }, { submitted: true, confirmed: true }]);
  try {
    const { doc, sent } = p;
    await p.send('yes');
    assert.equal(p.note().textContent, 'Not sent: the text is still in the terminal\'s input box.Send againOpen terminal');
    assert.equal(p.note().classList.contains('bad'), true);
    assert.deepEqual(p.buttons(), ['Send again', 'Open terminal']);
    assert.equal(doc.querySelectorAll('.chat-ububble-pending').length, 1, 'the bubble stays, and does not look sent');
    assert.equal(doc.querySelector('.chat-input').value, '', 'the text does not go back in the text box');
    assert.equal(doc.querySelector('.chat-comp-err').hidden, true);

    await p.send('next');
    assert.deepEqual(p.queued(), ['Queued: next']);
    assert.equal(doc.querySelector('.chat-queue-send').disabled, true, 'Send now would paste onto the text in the terminal');
    assert.equal(sent.length, 1);

    // Send again names the pane and the box that hold the text, also when the session shows another pane now.
    await p.replacePane('%2');
    doc.querySelector('.chat-send-again').click();
    await p.pause();
    assert.deepEqual(sent[1], { text: 'yes', attachments: [], paneId: '%1', boxId: BOX_ID });
    assert.deepEqual(p.buttons(), ['Send again', 'Open terminal'], 'still in the box: the line comes back');
    await p.replacePane('%1');

    doc.querySelector('.chat-send-again').click();
    await p.pause();
    assert.equal(p.note(), null);
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1);
    assert.equal(doc.querySelectorAll('.chat-ububble-pending').length, 0, 'a confirmed message looks normal');
    assert.equal(sent.length, 3, 'the queue waits for the turn of the message before it');

    await p.say({ id: 'u1', kind: 'user', rev: 1, text: 'yes' });
    assert.equal(doc.querySelectorAll('.chat-ububble').length, 1, 'the text is in the conversation one time');
    p.adapters[0].emitProgramStatus({ state: 'working' });
    p.adapters[0].emitProgramStatus({ state: 'done' });
    await p.pause();
    assert.deepEqual(sent[3], { text: 'next', attachments: [], paneId: '%1' });
  } finally {
    p.page.close();
  }
});

// Bug it catches (follow-up of #4760): after a new terminal width, Send again pressed nothing and did not say what to
// check, or the next one named the old box and was refused again.
test('Send again at a new width asks to check the line breaks, and the next one names the box as it shows now', async () => {
  const nowId = 'b'.repeat(64);
  const p = await bootSendPage('ct-unsure', [
    STILL_IN_BOX, { ...STILL_IN_BOX, boxId: nowId, unsure: true }, { submitted: true, confirmed: true }]);
  try {
    await p.send('yes');
    p.doc.querySelector('.chat-send-again').click();
    await p.pause();
    assert.match(p.note().textContent, /^Not sent: the terminal width changed\. Check the line breaks/);
    p.doc.querySelector('.chat-send-again').click();
    await p.pause();
    assert.equal(p.sent[2].boxId, nowId);
  } finally {
    p.page.close();
  }
});

// Bug it catches (#4760): the line stays after the owner pressed Enter in the terminal, or Open terminal does nothing.
test('the Not sent line goes away when the message comes in the transcript, and Open terminal shows the terminal', async () => {
  const p = await bootSendPage('ct-term-enter', [STILL_IN_BOX]);
  try {
    // The second message is sent before the server answers the first: it goes in the queue, not in the terminal.
    await Promise.all([p.send('yes'), p.send('next')]);
    assert.deepEqual([p.sent.length, p.queued()], [1, ['Queued: next']]);
    p.doc.querySelector('.chat-send-term').click();
    await p.pause();
    assert.equal(p.doc.querySelector('.pane-chat').hidden, true);
    p.doc.querySelector('#mobile-view-toggle button[data-view-mode="chat"]').click();
    await p.pause();
    assert.ok(p.note(), 'still not sent');
    await p.say({ id: 'u1', kind: 'user', rev: 1, text: 'yes' });
    assert.equal(p.note(), null);
    assert.equal(p.doc.querySelectorAll('.chat-ububble').length, 1);
    assert.equal(p.sent.length, 1);
  } finally {
    p.page.close();
  }
});

// Bug it catches (#4760): a send that the server could not check looks sent for good, or warns while the CLI works.
test('an unconfirmed message shows Not confirmed after 10 s while the CLI does not work, and holds the queue', async () => {
  const p = await bootSendPage('ct-unconf', [{ submitted: true, confirmed: false }]);
  try {
    const { doc } = p;
    await p.send('yes');
    assert.equal(p.note(), null, 'no line before 10 s');
    assert.equal(doc.querySelectorAll('.chat-ububble-pending').length, 1, 'an unconfirmed message does not look sent');
    await p.send('next');
    p.adapters[0].emitProgramStatus({ state: 'working' });
    for (const t of p.timers.timers) if (!t.cleared && !t.ran && t.ms === 10000) { t.ran = true; t.fn(); }
    await p.pause();
    assert.equal(p.note(), null, 'no line while the CLI works');
  } finally {
    p.page.close();
  }

  const idle = await bootSendPage('ct-unconf2', [{ submitted: true, confirmed: false }]);
  try {
    await idle.send('yes');
    await idle.send('next');
    assert.equal(idle.doc.querySelector('.chat-queue-send').disabled, true);
    for (const t of idle.timers.timers) if (!t.cleared && !t.ran && t.ms === 10000) { t.ran = true; t.fn(); }
    await idle.pause();
    assert.equal(idle.note().textContent, 'Not confirmed: look at the terminal.Open terminal');
    assert.deepEqual([idle.sent.length, idle.queued()], [1, ['Queued: next']], 'the queue waits for the confirmation');
    assert.equal(idle.doc.querySelector('.chat-queue-send').disabled, true, 'Send now would paste onto the text in the terminal');

    // The owner put another text in the terminal and sent it. The end of its turn says nothing about this message.
    idle.adapters[0].emitProgramStatus({ state: 'working' });
    await idle.say({ id: 'u1', kind: 'user', rev: 1, text: 'something else' });
    idle.adapters[0].emitProgramStatus({ state: 'done' });
    await idle.say();
    await idle.say();
    assert.ok(idle.note(), 'the message is not in the transcript, so its line stays');
    assert.deepEqual([idle.sent.length, idle.queued()], [1, ['Queued: next']]);

    await idle.say({ id: 'u2', kind: 'user', rev: 1, text: 'yes' });
    assert.equal(idle.note(), null);
  } finally {
    idle.page.close();
  }
});

// Bug it catches (#4760): another message in the transcript, also one that ends with the command, removed a slash command
// that the CLI did not take, and the queue went on.
for (const [name, answer, button] of [
  ['unconfirmed', { submitted: true, confirmed: false }, 'Open terminal'],
  ['stuck', STILL_IN_BOX, 'Send again'],
]) {
  test(`another message in the transcript does not clear a slash command that is ${name}`, async () => {
    const p = await bootSendPage(`ct-cmd-${name}`, [answer]);
    try {
      await p.send('/model opus');
      await p.send('next');
      for (const t of p.timers.timers) if (!t.cleared && !t.ran && t.ms === 10000) { t.ran = true; t.fn(); }
      await p.pause();
      assert.equal(p.buttons()[0], button);

      // The owner put another text in the terminal in place of the command, and sent it.
      p.adapters[0].emitProgramStatus({ state: 'working' });
      await p.say({ id: 'u0', kind: 'user', rev: 1, text: 'something else' });
      await p.say({ id: 'u1', kind: 'user', rev: 1, text: 'Explain /model opus' });
      p.adapters[0].emitProgramStatus({ state: 'done' });
      await p.say();
      assert.equal(p.buttons()[0], button, 'the command is not in the transcript, so its line stays');
      assert.deepEqual([p.sent.length, p.queued()], [1, ['Queued: next']]);

      await p.say({ id: 'u2', kind: 'user', rev: 1, text: '/model opus' });
      assert.equal(p.note(), null);
    } finally {
      p.page.close();
    }
  });
}

// Bug it catches (#4567 D3): queue accepted only one item, skipped past an editing row,
// lost order on failed Send now, or jumped ahead of waiting messages when idle.
test('multi-message queue keeps 3 rows, sends one per ended turn in order, supports Send now on row 2 and failed restore', async () => {
  const sent = [];
  let failNext = false;
  const sessions = [sessionRow({ id: 'ct-mq', cli: 'claude', label: 'mq', agentState: 'working' })];
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%3', cursor: 'c1', reset: false, events: [] }],
      onSend: (_url, body) => {
        if (failNext) {
          failNext = false;
          return jsonResp({ ok: true, submitted: false, cancelled: false, reason: 'busy' });
        }
        sent.push(body.text);
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%3' });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc, adapters, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-mq"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const input = doc.querySelector('.chat-input');
    const btn = doc.querySelector('.chat-submit-btn');
    for (const msg of ['One', 'Two', 'Three']) {
      input.value = msg;
      input.dispatchEvent(new w.Event('input', { bubbles: true }));
      assert.equal(btn.disabled, false, `Queue button must stay enabled for "${msg}"`);
      btn.click();
    }
    let rows = [...doc.querySelectorAll('.chat-queue-row')];
    assert.equal(rows.length, 3, 'all 3 queued messages must show as separate rows');
    assert.deepEqual(rows.map((r) => r.querySelector('.chat-queue-text').textContent), ['Queued: One', 'Queued: Two', 'Queued: Three']);

    // Send now on row 2 fails -> row 2 returns to index 1 (middle) with error banner.
    failNext = true;
    rows[1].querySelector('.chat-queue-send').click();
    await settle();
    await settle();
    rows = [...doc.querySelectorAll('.chat-queue-row')];
    assert.deepEqual(rows.map((r) => r.querySelector('.chat-queue-text').textContent), ['Queued: One', 'Queued: Two', 'Queued: Three']);
    assert.equal(doc.querySelector('.chat-comp-err').hidden, false);
    assert.match(doc.querySelector('.chat-comp-err').textContent, /busy/);

    // Send now on row 2 succeeds -> sends "Two", leaving [One, Three].
    rows[1].querySelector('.chat-queue-send').click();
    await settle();
    await settle();
    assert.deepEqual(sent, ['Two']);
    rows = [...doc.querySelectorAll('.chat-queue-row')];
    assert.deepEqual(rows.map((r) => r.querySelector('.chat-queue-text').textContent), ['Queued: One', 'Queued: Three']);

    // Add "Four" while working -> [One, Three, Four], then settle sends only "One".
    input.value = 'Four';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    btn.click();
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    await settle();
    assert.deepEqual(sent, ['Two', 'One']);
    assert.deepEqual([...doc.querySelectorAll('.chat-queue-row')].map((r) => r.querySelector('.chat-queue-text').textContent), ['Queued: Three', 'Queued: Four']);

    // While idle with messages waiting, a new message from the text box appends to the queue.
    assert.equal(btn.textContent, 'Queue', 'idle composer with waiting rows must show Queue');
    input.value = 'Five';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    btn.click();
    assert.deepEqual(sent, ['Two', 'One'], 'new message while queue waits must not jump ahead');
    assert.deepEqual([...doc.querySelectorAll('.chat-queue-row')].map((r) => r.querySelector('.chat-queue-text').textContent), ['Queued: Three', 'Queued: Four', 'Queued: Five']);

    // Open row 0 ("Three") in Edit, next turn ends -> queue pauses at Three until Save.
    adapters[0].emitProgramStatus({ state: 'working' });
    await settle();
    doc.querySelector('.chat-queue-row .chat-queue-edit').click();
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    assert.deepEqual(sent, ['Two', 'One'], 'editing head must pause the queue');
    doc.querySelector('.chat-queue-save').click();
    await settle();
    await settle();
    assert.deepEqual(sent, ['Two', 'One', 'Three'], 'saving paused head sends it once');

    // Next two turns send Four, then Five, in order.
    adapters[0].emitProgramStatus({ state: 'working' });
    adapters[0].emitProgramStatus({ state: 'idle' });
    await settle();
    await settle();
    assert.deepEqual(sent, ['Two', 'One', 'Three', 'Four']);
    adapters[0].emitProgramStatus({ state: 'working' });
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    await settle();
    assert.deepEqual(sent, ['Two', 'One', 'Three', 'Four', 'Five']);
    assert.equal(doc.querySelector('.chat-queue').hidden, true);

    // E2: removing a later row while head is open in Edit after settle must not clear wasWorking.
    adapters[0].emitProgramStatus({ state: 'working' });
    await settle();
    for (const msg of ['Keep', 'Drop']) {
      input.value = msg;
      input.dispatchEvent(new w.Event('input', { bubbles: true }));
      btn.click();
    }
    doc.querySelector('.chat-queue-row .chat-queue-edit').click();
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    [...doc.querySelectorAll('.chat-queue-row')][1].querySelector('.chat-queue-cancel').click();
    doc.querySelector('.chat-queue-save').click();
    await settle();
    await settle();
    assert.deepEqual(sent, ['Two', 'One', 'Three', 'Four', 'Five', 'Keep'], 'removing another row must not strand edited head after settle');
    assert.equal(doc.querySelector('.chat-queue').hidden, true);
  } finally {
    page.close();
  }
});

// Bug it catches (#4567 D4): queue Edit opened a 1-line box that hid the rest of a 6-line message
// and lacked cursor-at-end, cap at 8 lines, and phone full-width 16px layout.
test('queue Edit sizes a 6-line message to 6 lines, caps at 8, sets cursor at end, and styles phone layout', async () => {
  const sixLines = ['Line 1', 'Line 2', 'Line 3', 'Line 4', 'Line 5', 'Line 6'].join('\n');
  const sessions = [sessionRow({ id: 'ct-ed', cli: 'claude', label: 'ed', agentState: 'working' })];
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%4', cursor: 'c1', reset: false, events: [] }],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-ed"]').click();
    await settle();
    await settle();

    const input = doc.querySelector('.chat-input');
    input.value = sixLines;
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();

    const origGetCS = w.getComputedStyle.bind(w);
    w.getComputedStyle = (el) => {
      if (el.classList && el.classList.contains('chat-queue-input')) {
        return {
          lineHeight: '22px', fontSize: '16px', paddingTop: '4px', paddingBottom: '4px',
          borderTopWidth: '1px', borderBottomWidth: '1px', boxSizing: 'border-box',
        };
      }
      return origGetCS(el);
    };
    const origScrollH = Object.getOwnPropertyDescriptor(w.HTMLElement.prototype, 'scrollHeight');
    let mockedScrollH = 140; // 6 lines * 22px + 8px padding
    Object.defineProperty(w.HTMLElement.prototype, 'scrollHeight', {
      configurable: true,
      get() {
        return this.classList && this.classList.contains('chat-queue-input') ? mockedScrollH : (origScrollH ? origScrollH.get.call(this) : 0);
      },
    });
    try {
      doc.querySelector('.chat-queue-edit').click();
      const editInput = doc.querySelector('.chat-queue-input');
      assert.equal(editInput.value, sixLines);
      assert.equal(editInput.style.height, '142px', '6-line message must expand to show all 6 lines (scrollHeight + borders)');
      assert.equal(editInput.style.overflowY, 'hidden');
      assert.equal(editInput.selectionStart, sixLines.length, 'cursor must start at the end');
      assert.equal(editInput.selectionEnd, sixLines.length);
      assert.equal(doc.querySelector('.chat-queue').classList.contains('is-editing'), true);

      // Growing past 8 lines caps at 8 lines (8 * 22 + 10 = 186px) and scrolls inside.
      mockedScrollH = 260;
      editInput.value = Array.from({ length: 12 }, (_, i) => `Line ${i + 1}`).join('\n');
      editInput.dispatchEvent(new w.Event('input', { bubbles: true }));
      assert.equal(editInput.style.height, '186px', 'edit box must cap at 8 lines');
      assert.equal(editInput.style.overflowY, 'auto');
    } finally {
      if (origScrollH) Object.defineProperty(w.HTMLElement.prototype, 'scrollHeight', origScrollH);
      else delete w.HTMLElement.prototype.scrollHeight;
    }

    const css = readDash('terminal.css');
    assert.match(css, /\.chat-queue\s*\{[^}]*overflow-y:\s*auto/);
    assert.match(css, /\.chat-queue\.is-editing\s*\{[^}]*max-height:\s*45vh/);
    assert.match(css, /@media\s*\(pointer:\s*coarse\),\s*\(max-width:\s*700px\)\s*\{[^@]*\.chat-queue-row\.is-editing\s*\{[^}]*flex-direction:\s*column/);
    assert.match(css, /@media\s*\(pointer:\s*coarse\),\s*\(max-width:\s*700px\)\s*\{[^@]*\.chat-queue-input\s*\{[^}]*font-size:\s*16px/);
    assert.match(css, /\.chat-ububble-pending\s*\{[^}]*opacity:\s*0\.65/);
  } finally {
    page.close();
  }
});

// Bug it catches (#4567 D5): shrinking the stream from 700 px to 300 px (e.g. phone keyboard opening)
// with a 1 px upward scroll event turned tailFollow off and left the conversation scrolled up when taller again.
test('height changes keep tail-follow pinned even with a 1 px upward scroll event; user scroll up still detaches', async () => {
  let roCb = null;
  const sessions = [sessionRow({ id: 'ct-ht', cli: 'claude', label: 'ht', agentState: 'idle' })];
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%6', cursor: 'c1', reset: false, events: [{ id: 'a1', kind: 'assistant', text: 'latest' }] }],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.ResizeObserver = class {
        constructor(fn) { roCb = fn; }
        observe() {}
        disconnect() {}
      };
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-ht"]').click();
    await settle();
    await settle();

    const stream = doc.querySelector('.pane[data-session-id="ct-ht"] .chat-stream');
    let ch = 700;
    let sh = 2000;
    let st = 1300;
    Object.defineProperties(stream, {
      clientHeight: { configurable: true, get: () => ch },
      scrollHeight: { configurable: true, get: () => sh },
      scrollTop: { configurable: true, get: () => st, set: (v) => { st = Math.max(0, Math.min(sh - ch, v)); } },
    });

    // Establish baseline at the end of a 700 px view.
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '1');
    assert.equal(st, 1300);

    // Keyboard opens: height drops 700 -> 300 and a scroll event arrives 1 px up (1299).
    ch = 300;
    st = 1299;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '1', '1 px upward scroll during height change must not turn tail-follow off');
    assert.equal(st, 1700, 'stream must stay at the newest message after shrink');

    // Keyboard closes: height grows 300 -> 700, ResizeObserver keeps it at the end.
    ch = 700;
    assert.ok(roCb, 'ResizeObserver must be attached to .chat-stream');
    roCb();
    assert.equal(stream.dataset.tailFollow, '1');
    assert.equal(st, 1300, 'stream must stay at the newest message after growing back');

    // E3: expanding a <details> fold grows scrollHeight without changing clientHeight;
    // a user scroll up must detach tail-follow instead of snapping back to the bottom.
    sh = 2500;
    userWheelUp(w, stream);
    st = 1200;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '0', 'scrollHeight-only growth must not treat user scroll up as a resize');
    assert.equal(st, 1200, 'scroll up after fold expansion must not snap back to bottom');

    // While detached, scrollHeight-only growth must still let scrolling to the bottom re-attach tail-follow.
    sh = 2900;
    st = 2200;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '1', 'scrolling to bottom after scrollHeight change while detached must re-attach');

    // Real user scroll up at constant height turns tail-follow off.
    userWheelUp(w, stream);
    st = 500;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '0', 'user scroll up at constant height must detach tail-follow');
    assert.equal(st, 500);

    // Height changes while user is scrolled up must keep their place.
    ch = 300;
    roCb();
    assert.equal(stream.dataset.tailFollow, '0');
    assert.equal(st, 500, 'scrolled-up reader must keep their place on resize');
  } finally {
    page.close();
  }
});

// Bug it catches (#4571 D1): userEventMatchesPending checked strict equality, so a CLI prefix
// (like terminal query garbage or a Term draft) left both the transcript bubble with its picture
// and the dimmer pending bubble.
test('prefixed user event with picture replaces pending bubble, respects knownUserIds, order, and media-only sends', async () => {
  const prefix = '?62;4;9;22c>0;276;0c?2026;2$y';
  let pollN = 0;
  let emitNext = [];
  const sessions = [sessionRow({ id: 'ct-pfx', cli: 'claude', label: 'pfx', agentState: 'idle' })];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [() => {
        pollN += 1;
        if (pollN === 1) {
          return jsonResp({
            source: 'claude', paneId: '%1', cursor: 'c1', reset: false,
            events: [{ id: 'u0', kind: 'user', rev: 1, text: `${prefix}check this` }],
          });
        }
        const out = emitNext;
        emitNext = [];
        return jsonResp({ source: 'claude', paneId: '%1', cursor: `c${pollN}`, reset: false, events: out });
      }],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
      w.DASH_TERM_UPLOAD = {
        MAX_UPLOAD_FILES: 20,
        stageChatFiles: async (_id, files, opts) => {
          opts.onStage(files.map((f) => ({ path: `/tmp/up/${f.name}`, name: f.name, type: f.type, size: f.size })), [], false);
        },
      };
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-pfx"]').click();
    await settle();
    await settle();

    // Stage image and send "check this"; prior u0 (already prefixed) must not match.
    const fileInput = doc.querySelector('.chat-attach-input');
    Object.defineProperty(fileInput, 'files', { configurable: true, value: [new w.File(['x'], 'shot.png', { type: 'image/png' })] });
    fileInput.dispatchEvent(new w.Event('change'));
    await settle();
    const input = doc.querySelector('.chat-input');
    input.value = 'check this';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1, 'prior u0 logged before send must not match');

    // New user event with prefix + picture replaces the pending bubble and keeps the full prefixed text.
    emitNext = [{
      id: 'u1', kind: 'user', rev: 1,
      text: `${prefix}check this\n[Image: source: /tmp/up/shot.png]`,
      images: [{ ref: 'r1', mime: 'image/png', name: 'shot.png' }],
    }];
    // Trigger poll by clicking Send? Wait: use fake timers or direct reconcile check.
    // Re-check through real pending API with the exact DOM-created state by advancing the poll via visibility toggle.
    Object.defineProperty(doc, 'hidden', { configurable: true, value: true });
    doc.dispatchEvent(new w.Event('visibilitychange'));
    Object.defineProperty(doc, 'hidden', { configurable: true, value: false });
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0, 'prefixed user event must clear pending bubble');
    const bubbles = [...doc.querySelectorAll('.chat-ububble')];
    assert.equal(bubbles.length, 2, 'must leave u0 and one transcript bubble u1');
    assert.equal(bubbles[1].closest('.ct-u').dataset.evId, 'u1');
    assert.ok(bubbles[1].querySelector('img'), 'u1 must keep its picture');
    assert.ok(bubbles[1].textContent.includes(`${prefix}check this`), 'u1 must keep the full logged text including prefix');

    // Pure rule checks: media-only with prefix, in-order matching, and single consumption.
    const P = w.DASH_TERM_CHAT_PENDING;
    assert.equal(
      P.userEventMatchesPending(
        { id: 'm1', kind: 'user', text: `${prefix}\n'/tmp/up/only.png'` },
        { text: '', attachments: [{ path: '/tmp/up/only.png' }] },
      ),
      true,
      'media-only send must match prefixed event containing its uploaded path',
    );
    assert.equal(
      P.userEventMatchesPending(
        { id: 'm2', kind: 'user', text: 'unrelated text', images: [{ ref: 'r2', mime: 'image/png' }] },
        { text: '', attachments: [{ path: '/tmp/up/only.png' }] },
      ),
      false,
      'media-only send must not match an unrelated message with a different image',
    );

    const chat = {
      events: [
        { id: 'e0', kind: 'user', text: 'beta' },
        { id: 'e1', kind: 'user', text: 'alpha' },
      ],
      pending: [
        { id: 'p1', text: 'alpha', attachments: [], knownUserIds: new Set() },
        { id: 'p2', text: 'beta', attachments: [], knownUserIds: new Set() },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    assert.equal(P.reconcilePending(chat), true);
    assert.deepEqual(Array.from(chat.pending, (p) => p.id), ['p2'], 'beta must not match before alpha consumes e1 in order');
    assert.equal(chat.pending[0].knownUserIds.has('e0'), true, 'events before matched e1 must be marked known on later sends');
    assert.equal(chat.pending[0].knownUserIds.has('e1'), true, 'consumed event id must be marked known on remaining sends');
    // Second poll with no new events must not match p2 against e0 out of order.
    assert.equal(P.reconcilePending(chat), false, 'later poll must not clear p2 against earlier e0');
    assert.deepEqual(Array.from(chat.pending, (p) => p.id), ['p2'], 'p2 must remain pending until a user event after e1 arrives');
    chat.events.push({ id: 'e2', kind: 'user', text: 'beta' });
    assert.equal(P.reconcilePending(chat), true, 'new event after e1 must clear p2');
    assert.equal(chat.pending.length, 0);

    // An unmatched send before a matched send keeps earlier unconsumed events eligible, while later sends do not.
    const midChat = {
      events: [
        { id: 'e0', kind: 'user', text: 'beta' },
        { id: 'e1', kind: 'user', text: 'alpha' },
      ],
      pending: [
        { id: 'p0', text: 'missing', attachments: [], knownUserIds: new Set() },
        { id: 'p1', text: 'alpha', attachments: [], knownUserIds: new Set() },
        { id: 'p2', text: 'beta', attachments: [], knownUserIds: new Set() },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    assert.equal(P.reconcilePending(midChat), true);
    assert.deepEqual(Array.from(midChat.pending, (p) => p.id), ['p0', 'p2']);
    assert.equal(midChat.pending[0].knownUserIds.has('e0'), false, 'earlier unmatched send may still match earlier unconsumed e0');
    assert.equal(midChat.pending[0].knownUserIds.has('e1'), true, 'earlier unmatched send must not steal consumed e1');
    assert.equal(midChat.pending[1].knownUserIds.has('e0'), true, 'later send must not match e0 before p1 match e1');
    assert.equal(midChat.pending[1].knownUserIds.has('e1'), true, 'later send must not reuse consumed e1');
    assert.equal(P.reconcilePending(midChat), false, 'later poll must not clear p2 out of order');
    assert.deepEqual(Array.from(midChat.pending, (p) => p.id), ['p0', 'p2']);
  } finally {
    page.close();
  }
});

// Bug it catches (#4571 D3): reconcilePending matched only one pending send per user event, so when
// the CLI joined two or more consecutive sends into one event, earlier pending bubbles stayed stuck.
test('combined consecutive sends clear all matching pending bubbles without over-clearing or crossing knownUserIds', async () => {
  let emitNext = [];
  let pollN = 0;
  const sessions = [sessionRow({ id: 'ct-comb', cli: 'claude', label: 'comb', agentState: 'idle' })];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [() => {
        pollN += 1;
        const out = emitNext;
        emitNext = [];
        return jsonResp({ source: 'claude', paneId: '%1', cursor: `c${pollN}`, reset: false, events: out });
      }],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    const pollNow = async () => {
      Object.defineProperty(doc, 'hidden', { configurable: true, value: true });
      doc.dispatchEvent(new w.Event('visibilitychange'));
      Object.defineProperty(doc, 'hidden', { configurable: true, value: false });
      doc.dispatchEvent(new w.Event('visibilitychange'));
      await settle();
      await settle();
    };
    doc.querySelector('#srail-list .sitem[data-session-id="ct-comb"]').click();
    await settle();
    await settle();

    // Send two messages before poll delivers them joined into one event with a prefix.
    const input = doc.querySelector('.chat-input');
    for (const msg of ['first', 'second']) {
      input.value = msg;
      input.dispatchEvent(new w.Event('input', { bubbles: true }));
      doc.querySelector('.chat-submit-btn').click();
    }
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 2);

    emitNext = [{ id: 'u1', kind: 'user', rev: 1, text: 'draft first\nsecond' }];
    await pollNow();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0, 'combined event must clear both pending bubbles');
    assert.equal(doc.querySelectorAll('.chat-ububble').length, 1);

    // Pure rule checks for 3-send combine with attachments, duplicate ok/ok, and knownUserIds boundary.
    const P = w.DASH_TERM_CHAT_PENDING;
    const threeChat = {
      events: [{ id: 'e3', kind: 'user', text: "one\n'/tmp/up/a.png'\ntwo three\n'/tmp/up/c.png'" }],
      pending: [
        { id: 'p1', text: 'one', attachments: [{ path: '/tmp/up/a.png' }], knownUserIds: new Set() },
        { id: 'p2', text: 'two', attachments: [], knownUserIds: new Set() },
        { id: 'p3', text: 'three', attachments: [{ path: '/tmp/up/c.png' }], knownUserIds: new Set() },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    assert.equal(P.reconcilePending(threeChat), true);
    assert.equal(threeChat.pending.length, 0, 'three consecutive sends in one event must all clear');
    assert.equal(threeChat.fastPollUntil, 0);

    const dupOne = {
      events: [{ id: 'd1', kind: 'user', text: 'ok' }],
      pending: [
        { id: 'p1', text: 'ok', attachments: [], knownUserIds: new Set() },
        { id: 'p2', text: 'ok', attachments: [], knownUserIds: new Set() },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    assert.equal(P.reconcilePending(dupOne), true);
    assert.deepEqual(Array.from(dupOne.pending, (p) => p.id), ['p2'], 'single "ok" must clear only one of two duplicate pending sends');

    const dupBoth = {
      events: [{ id: 'd2', kind: 'user', text: 'ok\nok' }],
      pending: [
        { id: 'p1', text: 'ok', attachments: [], knownUserIds: new Set() },
        { id: 'p2', text: 'ok', attachments: [], knownUserIds: new Set() },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    assert.equal(P.reconcilePending(dupBoth), true);
    assert.equal(dupBoth.pending.length, 0, 'combined "ok\\nok" must clear both duplicate pending sends');

    const boundary = {
      events: [{ id: 'old', kind: 'user', text: 'pre\npost' }],
      pending: [
        { id: 'p1', text: 'pre', attachments: [], knownUserIds: new Set() },
        { id: 'p2', text: 'post', attachments: [], knownUserIds: new Set(['old']) },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    assert.equal(P.reconcilePending(boundary), false, 'event known to p2 must not combine p1 and p2');
    assert.equal(boundary.pending.length, 2);
  } finally {
    page.close();
  }
});

// Bug it catches (#4571 D4): an accepted send with no transcript match stayed dimmed forever
// instead of clearing after the next agent turn ends and post-turn reconciliation runs.
test('unmatched accepted bubble clears after next turn ends and post-turn poll reconciles (including queued dispatch and in-flight send)', async () => {
  let pollN = 0;
  let emitNext = [];
  let deferSend = false;
  let resolveSend = null;
  let deferPoll = false;
  let resolvePoll = null;
  const sessions = [sessionRow({ id: 'ct-exp', cli: 'claude', label: 'exp', agentState: 'idle' })];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [() => {
        pollN += 1;
        const out = emitNext;
        emitNext = [];
        const resp = jsonResp({ source: 'claude', paneId: '%1', cursor: `c${pollN}`, reset: false, events: out });
        if (deferPoll) {
          deferPoll = false;
          return new Promise((res) => { resolvePoll = () => res(resp); });
        }
        return resp;
      }],
      onSend: () => {
        if (deferSend) {
          deferSend = false;
          return new Promise((res) => { resolveSend = () => res(jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' })); });
        }
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc, adapters, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-exp"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const sendText = (text) => {
      const input = doc.querySelector('.chat-input');
      input.value = text;
      input.dispatchEvent(new w.Event('input', { bubbles: true }));
      doc.querySelector('.chat-submit-btn').click();
    };
    const pollNow = async () => {
      Object.defineProperty(doc, 'hidden', { configurable: true, value: true });
      doc.dispatchEvent(new w.Event('visibilitychange'));
      Object.defineProperty(doc, 'hidden', { configurable: true, value: false });
      doc.dispatchEvent(new w.Event('visibilitychange'));
      await settle();
      await settle();
    };

    // Subcase A: in-flight (not yet accepted) send is not cleared when a turn ends before acceptance.
    deferSend = true;
    sendText('inflight');
    await settle();
    adapters[0].emitProgramStatus({ state: 'working' });
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1, 'unaccepted send must not clear on turn end');

    // Accept after that turn ended -> stays until the NEXT turn ends.
    resolveSend();
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1, 'send accepted after turn end must stay while idle');

    // Subcase B: next turn starts (still visible) then ends with no match -> clears after post-turn poll.
    adapters[0].emitProgramStatus({ state: 'working' });
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1, 'accepted send must stay while turn is working');
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0, 'unmatched accepted send must clear after next turn ends');

    // Subcase C: matching event delivered in the post-turn poll replaces the pending bubble instead of dropping it.
    sendText('arrives-at-end');
    await settle();
    await settle();
    adapters[0].emitProgramStatus({ state: 'working' });
    await settle();
    emitNext = [{ id: 'u1', kind: 'user', rev: 1, text: 'arrives-at-end' }];
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0);
    assert.equal(doc.querySelectorAll('.ct-u[data-ev-id="u1"]').length, 1, 'event delivered with turn end must reconcile');

    // Subcase D: turn end while a poll is already in flight waits for a fresh post-turn poll before clearing.
    sendText('late');
    await settle();
    await settle();
    adapters[0].emitProgramStatus({ state: 'working' });
    await settle();
    deferPoll = true;
    await pollNow();
    const resolveStalePoll = resolvePoll;
    resolvePoll = null;
    assert.ok(resolveStalePoll, 'deferred poll must be in flight');
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    emitNext = [{ id: 'u2', kind: 'user', rev: 1, text: 'late' }];
    deferPoll = true;
    resolveStalePoll();
    await settle();
    await settle();
    const resolvePostTurnPoll = resolvePoll;
    resolvePoll = null;
    assert.ok(resolvePostTurnPoll, 'post-turn poll must be in flight after stale poll finishes');
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1, 'pending bubble must stay visible after stale poll finishes');
    assert.equal(doc.querySelectorAll('.ct-u[data-ev-id="u2"]').length, 0, 'u2 must not appear before post-turn poll completes');
    resolvePostTurnPoll();
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0);
    assert.equal(doc.querySelectorAll('.ct-u[data-ev-id="u2"]').length, 1, 'must wait for post-turn poll before clearing');

    // Subcase E: unmatched accepted bubble clears even when a queued follow-up dispatches on the same turn ending.
    sendText('ghost');
    await settle();
    await settle();
    adapters[0].emitProgramStatus({ state: 'working' });
    await settle();
    sendText('next-queued');
    await settle();
    assert.equal(doc.querySelectorAll('.chat-queue-row').length, 1);
    adapters[0].emitProgramStatus({ state: 'done' });
    await settle();
    await settle();
    const pendingBubbles = [...doc.querySelectorAll('[data-pending-id]')];
    assert.equal(pendingBubbles.length, 1, 'ghost must clear while newly dispatched next-queued stays pending');
    assert.match(pendingBubbles[0].textContent, /next-queued/);
  } finally {
    page.close();
  }
});

// Bug it catches (#4572): renderer guessed step kinds/labels from tool names, kept spinning when turnEnded was true,
// showed fallback raw input when output was empty, or omitted code on Codex Script steps.
test('Chat renderer uses reader stepKind/label directly, stops spinner when turn ended, and opens Codex Script to code', async () => {
  const events = [
    { id: 'u1', kind: 'user', rev: 1, text: 'Fix the build' },
    { id: 't-read', kind: 'tool', rev: 2, tool: 'Bash', stepKind: 'read', label: 'Read app.py', status: 'ok', output: '' },
    { id: 't-search', kind: 'tool', rev: 2, tool: 'custom', stepKind: 'search', label: 'Searched needle', status: 'ok', output: 'line 1' },
    { id: 't-agent', kind: 'tool', rev: 2, tool: 'custom', stepKind: 'agent', label: 'Started agent Reviewer', status: 'ok', output: '' },
    {
      id: 't-script',
      kind: 'tool',
      rev: 2,
      tool: 'exec',
      stepKind: 'run',
      label: 'Script: read_file, exec_command',
      input: 'await tools.read_file({ path: "a" });\nawait tools.exec_command({ cmd: "ls" });',
      output: 'ok-out',
      status: 'ok',
    },
    { id: 't-end', kind: 'tool', rev: 1, tool: 'run_command', stepKind: 'run', label: 'echo hi', status: 'pending', output: null },
    { id: 'm-cp', kind: 'meta', rev: 1, metaType: 'compacted', text: 'Conversation shortened', detail: 'Earlier checks passed.' },
  ];
  const session = sessionRow({ id: 'ct-4572', agentState: 'idle', chatSupported: true });
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeChatRouter({ sessions: [session], chatReplies: [{ cursor: 'c1', reset: false, events }] }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-4572"]').click();
    await settle();
    await settle();

    const stream = doc.querySelector('.chat-stream');
    // Renderer trusts reader stepKind (not tool='Bash') and never spins when turnEnded (idle).
    assert.equal(stream.querySelectorAll('.chat-step.is-now').length, 0, 'ended turn must not spin');
    const fold = stream.querySelector('details.chat-run-fold');
    assert.equal(
      fold.querySelector('.chat-run-label').textContent,
      'Read 1 file, ran 2 commands, searched once, started 1 agent',
    );
    const steps = [...fold.querySelectorAll('.chat-step')];
    assert.deepEqual(
      steps.map((s) => s.querySelector('.chat-step-label').textContent),
      ['Read app.py', 'Searched needle', 'Started agent Reviewer', 'Script: read_file, exec_command', 'echo hi'],
    );
    assert.equal(steps[0].querySelector('pre'), null, 'empty output must not render fallback input');
    assert.equal(steps[4].querySelector('pre'), null, 'ended step with no output must render no output box');
    const scriptPres = [...steps[3].querySelectorAll('pre')].map((p) => p.textContent);
    assert.equal(scriptPres.length, 2, 'Codex Script step opens to code plus output');
    assert.match(scriptPres[0], /tools\.exec_command/);
    assert.equal(scriptPres[1], 'ok-out');
    const cpFold = stream.querySelector('details.chat-meta-fold');
    assert.equal(cpFold.open, false);
    assert.equal(cpFold.querySelector('summary').textContent, 'Conversation shortened');
    assert.equal(cpFold.querySelector('pre').textContent, 'Earlier checks passed.');
  } finally {
    page.close();
  }
});

// Bug it catches (#4572 E1/E5/E7): live turn completion and dead sessions left pending steps spinning,
// question cards branched on AskUserQuestion, and OpenCode/Antigravity edit diffs returned null.
test('Live turnEnd and dead session stop spinner, question cards share one heading, and edit diffs match all CLIs', async () => {
  const events = [
    { id: 't1', kind: 'tool', rev: 1, tool: 'run_command', stepKind: 'run', label: 'npm test', status: 'pending', output: null },
    { id: 'p-cl', kind: 'prompt', rev: 1, promptId: 'pc', tool: 'AskUserQuestion', text: 'Q1?' },
    { id: 'p-cx', kind: 'prompt', rev: 1, promptId: 'px', tool: 'request_user_input', text: 'Q2?' },
    { id: 'p-oc', kind: 'prompt', rev: 1, promptId: 'po', tool: 'question', text: 'Q3?' },
    { id: 'p-ag', kind: 'prompt', rev: 1, promptId: 'pa', tool: 'ask_question', text: 'Q4?' },
    { id: 'e-oc', kind: 'tool', rev: 2, tool: 'edit', stepKind: 'edit', label: 'Edited a.js', status: 'ok',
      input: { filePath: '/repo/a.js', oldString: 'old1', newString: 'new1' }, output: '' },
    { id: 'e-ag', kind: 'tool', rev: 2, tool: 'replace_file_content', stepKind: 'edit', label: 'Edited b.js', status: 'ok',
      input: { TargetFile: '/repo/b.js', TargetContent: 'old2', ReplacementContent: 'new2' }, output: '' },
    { id: 'e-agm', kind: 'tool', rev: 2, tool: 'multi_replace_file_content', stepKind: 'edit', label: 'Edited c.js', status: 'ok',
      input: { TargetFile: '/repo/c.js', ReplacementChunks: [{ TargetContent: 'old3', ReplacementContent: 'new3' }] }, output: '' },
    { id: 'e-ocp', kind: 'tool', rev: 2, tool: 'patch', stepKind: 'edit', label: 'Edited d.js', status: 'ok',
      input: { patchText: '*** Update File: d.js\n@@\n-old4\n+new4' }, output: '' },
  ];
  const session = sessionRow({ id: 'ct-4572-live', agentState: 'working', chatSupported: true });
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeChatRouter({ sessions: [session], chatReplies: [{ cursor: 'c1', reset: false, events }] }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc, adapters, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-4572-live"]').click();
    await settle();
    await settle();
    sockets[0].open();
    adapters[0].emitProgramStatus({ state: 'working' });
    await settle();
    const stream = doc.querySelector('.chat-stream');
    // Initially working: t1 spins.
    assert.equal(stream.querySelectorAll('.chat-step.is-now').length, 1);

    // E5: all four CLIs share the exact heading "Question".
    const headings = [...stream.querySelectorAll('.chat-prompt .chat-fold-sum')].map((el) => el.textContent);
    assert.deepEqual(headings, ['Question', 'Question', 'Question', 'Question']);

    // E7: OpenCode oldString/newString, Antigravity TargetContent/ReplacementContent, ReplacementChunks, and patchText render diffs.
    const md = w.DASH_TERM_CHAT_MD;
    for (const ev of events.slice(5)) {
      const diff = md.extractTextDiff(ev);
      assert.ok(diff && diff.added === 1 && diff.removed === 1, `expected diff for ${ev.id}`);
    }

    // E1: transition working -> idle with no new events stops the spinner via syncAgentState + groupSig.
    adapters[0].emitProgramStatus({ state: 'idle' });
    await settle();
    assert.equal(stream.querySelectorAll('.chat-step.is-now').length, 0, 'idle turn must stop spinner immediately');

    // E1: dead session helper reports turnEnded true even when resolveSessionAgentStatus returns null.
    assert.equal(w.DASH_TERM_CHAT_RUN.isTurnEnded({ dead: true }, { status: 'exited' }, null), true);
  } finally {
    page.close();
  }
});

// Bug it catches (#4575 D3): a multiline Claude message wrapped in <pasted_content id="..."> stayed
// tagged in the transcript and left its dimmer pending sent bubble behind.
test('normalized multiline Claude transcript replaces matching pending sent bubble', async () => {
  const multiline = 'line 1\nline 2\nline 3';
  let pollN = 0;
  let emitNext = [];
  const sessions = [sessionRow({ id: 'ct-paste', cli: 'claude', label: 'paste', agentState: 'idle' })];
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [() => {
        pollN += 1;
        const out = emitNext;
        emitNext = [];
        return jsonResp({ source: 'claude', paneId: '%1', cursor: `c${pollN}`, reset: false, events: out });
      }],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-paste"]').click();
    await settle();
    await settle();

    const input = doc.querySelector('.chat-input');
    input.value = multiline;
    input.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    await settle();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1, 'sent multiline message starts pending');

    // Normalize a real Claude 2.1.358 <pasted_content> record through dashboard_server_term_chat_norm.py.
    const scriptsDir = path.join(HERE, '..');
    const rawRec = {
      type: 'user',
      uuid: 'p1',
      message: {
        content: `<pasted_content id="6b5e">${multiline}</pasted_content id="6b5e">`,
      },
    };
    const normEvents = JSON.parse(execFileSync('python3', [
      '-c',
      'import json, sys, tempfile\n'
      + 'from pathlib import Path\n'
      + 'sys.path.insert(0, sys.argv[1])\n'
      + 'import dashboard_server_term_chat_norm as norm\n'
      + 'rec = json.loads(sys.stdin.read())\n'
      + 'with tempfile.TemporaryDirectory() as td:\n'
      + '    proj = Path(td) / "projects" / "-tmp-repo"\n'
      + '    proj.mkdir(parents=True)\n'
      + '    fp = proj / "pasted.jsonl"\n'
      + '    fp.write_text(json.dumps(rec) + "\\n", encoding="utf-8")\n'
      + '    res = norm.read_chat_from_meta(\n'
      + '        "ct-paste",\n'
      + '        {"paneId": "%1", "kind": "lane-fast", "cli": "claude",\n'
      + '         "agentSessionId": "pasted", "transcriptPath": str(fp)},\n'
      + '        claude_roots=[td],\n'
      + '    )\n'
      + 'sys.stdout.write(json.dumps(res["events"]))\n',
      scriptsDir,
    ], { input: JSON.stringify(rawRec), encoding: 'utf8' }));
    emitNext = normEvents;
    Object.defineProperty(doc, 'hidden', { configurable: true, value: true });
    doc.dispatchEvent(new page.w.Event('visibilitychange'));
    Object.defineProperty(doc, 'hidden', { configurable: true, value: false });
    doc.dispatchEvent(new page.w.Event('visibilitychange'));
    await settle();
    await settle();

    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0, 'normalized multiline event must clear pending bubble');
    const bubbles = [...doc.querySelectorAll('.chat-ububble')];
    assert.equal(bubbles.length, 1, 'must leave one transcript bubble');
    assert.equal(bubbles[0].closest('.ct-u').dataset.evId, 'p1:0');
    assert.ok(bubbles[0].textContent.includes('line 1') && bubbles[0].textContent.includes('line 3'));
    assert.equal(bubbles[0].textContent.includes('pasted_content'), false, 'must not show pasted_content tags');
  } finally {
    page.close();
  }
});

// Bug it catches (#4575 D4): Markdown file:// links passed {} to safeLinkUrl so they fell through
// to plain text showing the full file:// address instead of a link through the terminal file route.
test('Markdown file:// links render label through terminal file route without showing the address', async () => {
  const sessions = [sessionRow({ id: 'ct-file', cli: 'antigravity', label: 'agy', host: 'my-host.local', agentState: 'idle' })];
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({
      sessions,
      chatReplies: [{
        source: 'antigravity',
        paneId: '%1',
        cursor: 'c1',
        reset: false,
        events: [{
          id: 'a1',
          kind: 'assistant',
          rev: 1,
          text: 'See [notes.txt](file:///tmp/notes.txt) and [spec.pdf](file:///tmp/spec.pdf).\n\n| File |\n| --- |\n| [notes.txt](file:///tmp/notes.txt) |',
        }],
      }],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-file"]').click();
    await settle();
    await settle();
    const stream = doc.querySelector('.chat-stream');
    const links = [...stream.querySelectorAll('a.chat-file-link[data-file-link="1"]:not(.chat-media-open)')];
    assert.equal(links.length, 2, 'paragraph and table cell must both render file links');
    for (const a of links) {
      assert.equal(a.textContent, 'notes.txt');
      assert.equal(a.getAttribute('href'), '/api/terms/ct-file/file?path=%2Ftmp%2Fnotes.txt');
    }
    const pdfCard = stream.querySelector('.chat-media-card.is-pdf');
    assert.ok(pdfCard, 'file:// PDF link must render a PDF media card');
    assert.match(pdfCard.textContent, /spec\.pdf/);
    assert.equal(pdfCard.querySelector('a.chat-media-open').getAttribute('href'), '/api/terms/ct-file/file?path=%2Ftmp%2Fspec.pdf');
    assert.equal(stream.textContent.includes('file://'), false, 'visible text must not contain raw file:// address');

    const md = w.DASH_TERM_CHAT_MD;
    // An image card drops the line from SVG source links in prose and inline code.
    const source = md.renderMarkdown(doc, 'src/a.svg#L2-L3 and `src/b.svg#L4`', { sessionId: 'ct-file' });
    assert.deepEqual([...source.querySelectorAll('a.chat-file-link')].map(a => a.getAttribute('href')), [
      '/api/terms/ct-file/file?path=src%2Fa.svg&line=2#L2',
      '/api/terms/ct-file/file?path=src%2Fb.svg&line=4#L4',
    ]);

    // Host check: matching sessionHost links; different host stays plain text.
    const okHost = md.renderMarkdown(doc, '[notes.txt](file://my-host.local/tmp/notes.txt)', { sessionId: 'ct-file', sessionHost: 'my-host.local' });
    const okLink = okHost.querySelector('a.chat-file-link[data-file-link="1"]');
    assert.ok(okLink);
    assert.equal(okLink.textContent, 'notes.txt');
    assert.equal(okLink.getAttribute('href'), '/api/terms/ct-file/file?path=%2Ftmp%2Fnotes.txt');
    assert.equal(okHost.textContent.includes('file://'), false);

    const badHost = md.renderMarkdown(doc, '[notes.txt](file://other-host.local/tmp/notes.txt)', { sessionId: 'ct-file', sessionHost: 'my-host.local' });
    assert.equal(badHost.querySelector('a'), null);
    assert.match(badHost.textContent, /notes\.txt \(file:\/\/other-host\.local\/tmp\/notes\.txt\)/);
  } finally {
    page.close();
  }
});

// Bug it catches (#4575 D5): after Send was accepted while agentState was still idle,
// the button stayed Send until the next /api/terms?state=1 poll and a second message was sent immediately.
test('accepted send immediately swaps Send to Queue and queues a second submission before the next state poll', async () => {
  const sent = [];
  let statePolls = 0;
  let timers;
  const sessions = [sessionRow({ id: 'ct-imm', cli: 'claude', label: 'imm', agentState: 'idle', agentUpdatedAt: '2026-12-30T14:00:05Z' })];
  const baseRouter = makeInteractiveChatRouter({
    sessions,
    chatReplies: [{ source: 'claude', paneId: '%2', cursor: 'c1', reset: false, events: [] }],
    onSend: (_url, body) => {
      sent.push(body);
      return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%2' });
    },
  });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms?state=1') {
        statePolls += 1;
        return jsonResp({ unlocked: true, sessions });
      }
      return baseRouter(url, opts);
    },
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-imm"]').click();
    await settle();
    await settle();
    // Mark socket connected so entry.status === 'connected' (healthy === true), matching a live Chat tab.
    page.sockets[0].open();
    await settle();
    const submitBtn = doc.querySelector('.chat-submit-btn');
    const stopBtn = doc.querySelector('.chat-stop-btn');
    const input = doc.querySelector('.chat-input');
    assert.equal(submitBtn.textContent, 'Send');
    assert.equal(stopBtn.hidden, true);
    assert.equal(statePolls, 0);

    input.value = 'first message';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    submitBtn.click();
    await settle();
    await settle();

    assert.equal(sent.length, 1);
    assert.equal(sent[0].text, 'first message');
    assert.equal(statePolls, 0, 'no state poll has fired yet');
    assert.equal(submitBtn.textContent, 'Queue', 'button must swap to Queue right after accepted send');
    assert.equal(stopBtn.hidden, false, 'Stop button must show during temporary working state');

    input.value = 'second message';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    submitBtn.click();
    await settle();
    await settle();

    assert.equal(sent.length, 1, 'second submission before next state poll must enter the queue');
    assert.equal(doc.querySelector('.chat-queue').hidden, false);
    assert.match(doc.querySelector('.chat-queue-text').textContent, /second message/);

    // Connected chat poll (500 ms) and Edit->Cancel must not auto-send the queued follow-up during sendWorking.
    timers.flush(500);
    await settle();
    await settle();
    assert.equal(sent.length, 1, '500 ms chat poll on a connected tab must not auto-send queued message');
    doc.querySelector('.chat-queue-edit').click();
    doc.querySelector('.chat-queue-edit-cancel').click();
    await settle();
    await settle();
    assert.equal(sent.length, 1, 'exiting queue edit during sendWorking must not auto-send queued message');
    assert.equal(doc.querySelector('.chat-queue').hidden, false);
  } finally {
    page.close();
  }
});

// Bug it catches (#4575 D5): stale pre-send state cleared temporary working state, a newer Board state
// with the same agentState failed to take precedence, or the 10 s expiry failed / falsely fired turn-end logic.
test('temporary post-send working state ignores pre-send reports, yields to newer Board state, and expires at 10 seconds', async () => {
  const sent = [];
  let failSend = false;
  let clock;
  const startMs = Date.parse('2026-12-30T14:00:10.000Z');
  let polledSession = sessionRow({
    id: 'ct-clk',
    cli: 'claude',
    label: 'clk',
    agentState: 'idle',
    agentUpdatedAt: '2026-12-30T14:00:05Z',
  });
  const baseRouter = makeInteractiveChatRouter({
    sessions: [polledSession],
    chatReplies: [{ source: 'claude', paneId: '%3', cursor: 'c1', reset: false, events: [] }],
    onSend: (_url, body) => {
      if (failSend) return jsonResp({ ok: false, submitted: false, reason: 'busy' });
      sent.push(body);
      return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%3' });
    },
  });

  function installFakeClock(w, initialMs) {
    let now = initialMs;
    let nextId = 1;
    const tasks = [];
    w.Date.now = () => now;
    w.setTimeout = (fn, ms = 0) => {
      const id = nextId++;
      tasks.push({ id, fn, due: now + Number(ms), interval: 0, cleared: false });
      return id;
    };
    w.clearTimeout = (id) => {
      const rec = tasks.find((t) => t.id === id);
      if (rec) rec.cleared = true;
    };
    w.setInterval = (fn, ms = 0) => {
      const step = Math.max(1, Number(ms));
      const id = nextId++;
      tasks.push({ id, fn, due: now + step, interval: step, cleared: false });
      return id;
    };
    w.clearInterval = (id) => {
      const rec = tasks.find((t) => t.id === id);
      if (rec) rec.cleared = true;
    };
    return {
      get now() { return now; },
      async advance(ms) {
        const target = now + ms;
        while (true) {
          let earliest = null;
          for (const t of tasks) {
            if (t.cleared || t.due > target) continue;
            if (!earliest || t.due < earliest.due) earliest = t;
          }
          if (!earliest) break;
          now = earliest.due;
          if (earliest.interval > 0) earliest.due += earliest.interval;
          else earliest.cleared = true;
          earliest.fn();
          await settle();
          await settle();
        }
        now = target;
        await settle();
        await settle();
      },
    };
  }

  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms?state=1') {
        return jsonResp({ unlocked: true, sessions: [{ ...polledSession }] });
      }
      return baseRouter(url, opts);
    },
    setup: (w) => {
      loadLinksHelper(w);
      clock = installFakeClock(w, startMs);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-clk"]').click();
    await settle();
    await settle();
    // Mark socket connected so entry.status === 'connected' (healthy === true), matching a live Chat tab.
    page.sockets[0].open();
    await settle();
    const submitBtn = doc.querySelector('.chat-submit-btn');
    const stopBtn = doc.querySelector('.chat-stop-btn');
    const input = doc.querySelector('.chat-input');
    const sendText = async (text) => {
      input.value = text;
      input.dispatchEvent(new w.Event('input', { bubbles: true }));
      submitBtn.click();
      await settle();
      await settle();
    };

    // Advance 2s to 14:00:12.000Z so the 5s state polls (at :15Z and :20Z) both fall inside the 10s window.
    await clock.advance(2000);
    await sendText('one');
    assert.equal(submitBtn.textContent, 'Queue');
    assert.equal(stopBtn.hidden, false);

    // State report from before the send (14:00:11Z) cannot clear temporary working state.
    polledSession = { ...polledSession, agentState: 'idle', agentUpdatedAt: '2026-12-30T14:00:11Z' };
    await clock.advance(3000); // 14:00:15Z poll
    assert.equal(submitBtn.textContent, 'Queue', 'pre-send report must not clear working state');
    assert.equal(stopBtn.hidden, false);

    // Same-second report (14:00:12Z) also cannot prove it is newer than the send.
    polledSession = { ...polledSession, agentState: 'idle', agentUpdatedAt: '2026-12-30T14:00:12Z' };
    await clock.advance(5000); // 14:00:20Z poll
    assert.equal(submitBtn.textContent, 'Queue', 'same-second report must not clear working state');
    assert.equal(stopBtn.hidden, false);

    // Wait remaining 2s to 14:00:22Z (10s after 'one'): temporary working state expires.
    await clock.advance(2000);
    assert.equal(stopBtn.hidden, true, 'temporary working state must expire after 10 seconds');
    assert.equal(submitBtn.textContent, 'Send', 'button must revert to Send when temporary state expires');

    // Send 'two' at 14:00:22Z, queue 'three', then deliver a newer idle report (14:00:23Z) at 14:00:25Z.
    await sendText('two');
    assert.equal(submitBtn.textContent, 'Queue');
    assert.equal(stopBtn.hidden, false);
    await sendText('three');
    assert.equal(sent.length, 2);
    polledSession = { ...polledSession, agentState: 'idle', agentUpdatedAt: '2026-12-30T14:00:23Z' };
    await clock.advance(3000); // 14:00:25Z poll
    assert.equal(stopBtn.hidden, true, 'newer idle Board state must clear temporary working state');
    assert.equal(submitBtn.textContent, 'Queue', 'button stays Queue while a follow-up remains queued');
    doc.querySelector('.chat-queue-cancel').click();
    assert.equal(submitBtn.textContent, 'Send');

    // Failed send must not activate temporary working state.
    failSend = true;
    await sendText('fail-me');
    assert.equal(submitBtn.textContent, 'Send');
    assert.equal(stopBtn.hidden, true);
    failSend = false;

    // Expiry check at 14:00:25Z: send 'four', queue 'five', keep reports stale; expires at exactly 10 s.
    polledSession = { ...polledSession, agentState: 'idle', agentUpdatedAt: '2026-12-30T14:00:23Z' };
    await sendText('four');
    assert.equal(submitBtn.textContent, 'Queue');
    assert.equal(stopBtn.hidden, false);
    await sendText('five');
    assert.equal(sent.length, 3);
    await clock.advance(9999);
    assert.equal(stopBtn.hidden, false, 'temporary working state must remain active at 9,999 ms');
    await clock.advance(1);
    assert.equal(stopBtn.hidden, true, 'temporary working state must expire at 10,000 ms');
    assert.equal(sent.length, 3, 'expiry must not falsely trigger auto-send of queued follow-up');
    await clock.advance(5000);
    assert.equal(sent.length, 3, 'stale idle poll after 10 s expiry must not falsely auto-send queued follow-up');
    assert.ok(doc.querySelector('[data-pending-id]'), 'expiry must not clear unmatched pending bubble');
    doc.querySelector('.chat-queue-cancel').click();
    assert.equal(submitBtn.textContent, 'Send', 'button reverts to Send after expiry with empty queue');
  } finally {
    page.close();
  }
});

// Bug it catches (#4601): background command updates broke runs, failed/stopped steps lacked exit code
// or stopped label, and Chat Find could hit hidden background successes instead of plain hook text.
test('background updates keep one run, show failed/stopped exit codes, and merge incrementally', async () => {
  const session = sessionRow({ id: 'ct-4601', repo: 'conveyor-belt', cli: 'antigravity', agentState: 'idle', chatSupported: true });
  const events1 = [
    { id: 'tool:c1', kind: 'tool', rev: 2, callId: 'c1', tool: 'run_command', stepKind: 'run', label: 'make ok', status: 'running', output: 'started in background', ts: '2026-12-30T10:00:00Z' },
    { id: 'tool:orphan-ok', kind: 'tool', rev: 3, callId: 'orphan-ok', tool: '', bgUpdate: true, status: 'ok', output: 'secret-hidden-ok', ts: '2026-12-30T10:00:02Z' },
    { id: 'tool:c2', kind: 'tool', rev: 2, callId: 'c2', tool: 'run_command', stepKind: 'run', label: 'make fail', status: 'error', isError: true, exitCode: 1, output: 'boom', ts: '2026-12-30T10:00:03Z' },
    { id: 'tool:c3', kind: 'tool', rev: 2, callId: 'c3', tool: 'run_command', stepKind: 'run', label: 'sleep 99', status: 'stopped', exitCode: 143, output: '', ts: '2026-12-30T10:00:04Z' },
    { id: 'tool:orphan-err', kind: 'tool', rev: 3, callId: 'orphan-err', tool: '', bgUpdate: true, status: 'error', exitCode: 2, output: 'orphan boom', ts: '2026-12-30T10:00:05Z' },
    { id: 'h1', kind: 'meta', rev: 1, metaType: 'hook', hookKind: 'conveyor', hookName: 'Stop', text: 'Conveyor: conveyor-belt: idle', detail: 'Conveyor: conveyor-belt: idle' },
  ];
  const events2 = [
    { id: 'tool:c1', kind: 'tool', rev: 3, callId: 'c1', tool: '', bgUpdate: true, status: 'ok', exitCode: 0, output: 'all green', ts: '2026-12-30T10:00:10Z' },
    { ...events1[0], id: 'tool:c4', callId: 'c4', label: 'make next' },
  ];
  let timers;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({
      sessions: [session],
      chatReplies: [
        { source: 'antigravity', cursor: 'c1', reset: false, events: events1 },
        { source: 'antigravity', cursor: 'c2', reset: false, events: events2 },
      ],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.Date.now = () => Date.parse('2026-12-30T12:00:00Z');
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-4601"]').click();
    await settle();
    await settle();
    const stream = doc.querySelector('.chat-stream');
    assert.equal(stream.querySelectorAll('details.chat-run-fold').length, 1, 'hidden bg success must not split the run');
    assert.equal(stream.querySelector('details.chat-run-fold .chat-err').textContent, '1 failed');
    assert.equal(stream.querySelector('details.chat-run-fold .chat-stopped').textContent, '1 stopped');
    const bgTFmt = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
    const bgDtFmt = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
    const c1T = bgTFmt.format(new Date('2026-12-30T10:00:00Z'));
    const c2T = bgTFmt.format(new Date('2026-12-30T10:00:03Z'));
    const c3T = bgTFmt.format(new Date('2026-12-30T10:00:04Z'));
    const orphanDt = bgDtFmt.format(new Date('2026-12-30T10:00:05Z'));
    const stepMetas = [...stream.querySelectorAll('.chat-run-fold .chat-step-meta')].map((el) => el.textContent.trim());
    assert.equal(stepMetas[0], `failed (exit code 1)${c2T}`);
    assert.equal(stepMetas[1], `stopped (exit code 143)${c3T}`);
    // An idle turn used to hide the background step before the result arrived.
    const live = stream.querySelector('.chat-run > .chat-step.is-now');
    assert.equal(live.querySelector('.chat-step-badge').textContent, 'Running in background');
    assert.equal(live.querySelector('[data-step-start-ms]').textContent, '120m');
    page.w.DASH_TERM_CHAT_RUN.updateActiveTimes(stream, page.w.Date.now() + 5000);
    assert.equal(live.querySelector('.chat-step-time').textContent, '120m 5s');
    assert.ok(!stream.textContent.includes('secret-hidden-ok'));
    const metaFolds = [...stream.querySelectorAll('details.chat-meta-fold.chat-meta-quiet')];
    assert.equal(metaFolds.length, 2);
    assert.equal(metaFolds[0].querySelector('summary').textContent, `Background command failed (exit code 2)${orphanDt}`);
    assert.equal(metaFolds[0].querySelector('pre').textContent, 'orphan boom');
    assert.equal(metaFolds[1].querySelector('summary').textContent, 'Conveyor: idle');

    // Incremental poll merges bgUpdate into c1 with output and total duration (10s).
    timers.flush(5000);
    await settle();
    await settle();
    const c1El = stream.querySelector('.chat-run-fold .chat-step[data-step-id="tool:c1"]');
    assert.equal(c1El.querySelector('pre.chat-tool-out').textContent, 'all green');
    assert.equal(c1El.querySelector('.chat-step-meta').textContent.trim(), `${c1T}\u00a0· 10s`);

    // The exit banner used to leave the background spinner until the next poll.
    page.sockets[0].open();
    assert.ok(stream.querySelector('.is-now[data-step-id="tool:c4"]'));
    page.sockets[0].receive(JSON.stringify({ type: 'exited', exitStatus: 0 }));
    assert.match(doc.getElementById('banner-disc-text').textContent, /Session exited/);
    assert.ok(stream.querySelector('.chat-run-fold [data-step-id="tool:c4"]'));
    assert.equal(stream.querySelector('.is-now'), null);
  } finally {
    page.close();
  }
});

test('background list tracks incremental steps once, jumps to each original and disappears after the last result', async () => {
  const session = sessionRow({ id: 'ct-bg', cli: 'claude', agentState: 'idle', chatSupported: true });
  const tasks = ['Wait for the release tests to finish', 'Check the release notes for private names', 'Compare model prices']
    .map((label, i) => ({
      id: 'tool:' + i, callId: String(i), kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2,
      label, status: 'running', ts: `2026-12-30T10:00:0${i}Z`,
    }));
  const result = (i, status) => ({ ...tasks[i], rev: 3, bgUpdate: true, status, ts: '2026-12-30T10:00:10Z' });
  let timers;
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: makeChatRouter({
      sessions: [session],
      chatReplies: [
        [{ ...tasks[0], rev: 1, status: 'pending' }],
        [tasks[0]],
        [...tasks, { id: 'later', kind: 'assistant', text: 'Still checking.' }],
        [result(0, 'ok'), result(1, 'error')],
        [result(2, 'ok')],
      ].map((events, i) => ({ source: 'claude', cursor: 'c' + i, reset: false, events })),
    }),
    setup: (w) => {
      timers = installFakeTimers(w);
      w.Date.now = () => Date.parse('2026-12-30T10:00:15Z');
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-bg"]').click();
    await settle();
    const poll = async () => {
      timers.flush(5000);
      await settle();
    };
    const strip = doc.querySelector('.chat-background');
    const toggle = strip.querySelector('button');
    const list = strip.querySelector('.chat-bg-list');
    assert.ok(strip.hidden, 'pending foreground step');
    function visit(i, count) {
      assert.equal(strip.hidden, false);
      assert.equal(toggle.querySelector('b').textContent, count + ' running in background');
      toggle.click();
      assert.equal(list.hidden, false);
      assert.equal(list.children.length, count);
      const row = list.children[i];
      assert.equal(row.querySelector('span').textContent, tasks[i].label);
      assert.equal(row.querySelector('time').textContent, (15 - i) + 's');
      const target = doc.querySelector(`.chat-stream [data-step-id="${tasks[i].id}"] summary`);
      let scrolled = false;
      target.scrollIntoView = () => { scrolled = true; };
      row.click();
      assert.ok(scrolled);
      assert.equal(doc.activeElement, target);
      assert.ok(list.hidden);
      assert.equal(toggle.getAttribute('aria-expanded'), 'false');
    }
    await poll();
    visit(0, 1);
    await poll();
    visit(1, 3);
    visit(2, 3);
    toggle.click();
    await poll();
    assert.equal(list.children.length, 1);
    assert.equal(list.querySelector('span').textContent, tasks[2].label);
    assert.equal(toggle.querySelector('time').textContent, '13s');
    await poll();
    assert.ok(strip.hidden);
    assert.equal(list.children.length, 0);
  } finally {
    page.close();
  }
});

// Bug it catches (#4630): Chat mode kept terminal PTY telemetry in #sbar instead of Option A,
// leaked the timer when hidden/switched, broke #btn-sbar-end, or dropped .sbar-chat restore on Terminal switch.
test('Option A chat status line renders live state, timer, model/effort, mode, queued chip, sync, and End, then restores Terminal #sbar', async () => {
  const baseNow = Date.UTC(2026, 11, 30, 12, 0, 0);
  let nowMs = baseNow;
  const intervals = [];
  const origNow = Date.now;
  const session = sessionRow({
    id: 'ct-sbar',
    cli: 'claude',
    model: 'Opus 5.6',
    effort: 'high',
    mode: 'auto',
    agentState: 'working',
    agentNote: 'Reading terminal.css',
    agentUpdatedAt: new Date(baseNow - 18_000).toISOString(),
    chatSupported: true,
  });
  const shellSession = sessionRow({ id: 'ct-sh-sbar', kind: 'shell-local', cli: 'shell-local', label: 'plain shell', chatSupported: false });
  let timers;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url, opts) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [session, shellSession], targets: [], foremen: [] });
      }
      if (url === '/api/terms?state=1') return jsonResp({ sessions: [{ ...session }, { ...shellSession }] });
      if (url === '/api/terms/ticket' && opts?.method === 'POST') return jsonResp({ ticket: 'tk-1' });
      if (String(url).includes('/chat?')) {
        return jsonResp({ source: 'claude', cursor: 'c1', reset: false, usage: { tokens: 108_000, limit: 200_000, pct: 54 }, events: [] });
      }
      return jsonResp({}, 404);
    },
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      Date.now = () => nowMs;
      w.Date.now = () => nowMs;
      let nextIv = 1;
      w.setInterval = (fn, ms) => {
        const rec = { id: nextIv++, fn, ms, cleared: false };
        intervals.push(rec);
        return rec.id;
      };
      w.clearInterval = (id) => {
        const rec = intervals.find((r) => r.id === id);
        if (rec) rec.cleared = true;
      };
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    const sbar = doc.getElementById('sbar');
    const endBtn = doc.getElementById('btn-sbar-end');
    doc.querySelector('#srail-list .sitem[data-session-id="ct-sbar"]').click();
    await settle();
    await settle();

    assert.equal(sbar.classList.contains('sbar-chat'), true);
    assert.equal(sbar.getAttribute('role'), 'status');
    assert.equal(sbar.getAttribute('aria-label'), 'Chat status line');
    assert.equal(sbar.querySelector('.sbar-chat-left .dot').className, 'dot dot-info');
    assert.equal(sbar.querySelector('.sbar-chat-left strong').textContent, 'Working');
    assert.equal(sbar.querySelector('.sbar-chat-left .muted').textContent, ' · Reading terminal.css · 0:18');
    assert.equal(sbar.querySelector('.sbar-chat-model').textContent, 'Opus 5.6');
    assert.equal(sbar.querySelector('.sbar-chat-effort').textContent, ' · high');
    assert.equal(sbar.querySelector('.sbar-chat-mode').textContent, 'Auto-edit');
    assert.equal(sbar.querySelector('.sbar-chat-ctx').hidden, false);
    assert.equal(sbar.querySelector('.sbar-chat-ctx-pct').textContent, '54%');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-detail').textContent, ' · 108k / 200k');
    assert.equal(sbar.querySelector('.ctx-fill').className, 'ctx-fill');
    assert.equal(sbar.querySelector('.sbar-chat-sync').textContent, 'Live');
    assert.equal(sbar.querySelector('.sbar-chat-right').lastElementChild, endBtn, 'End button stays inside Chat right group');
    assert.equal(endBtn.hidden, false);

    // Live 1s elapsed timer ticks only while visible & working.
    const tickIv = intervals.find((r) => !r.cleared && r.ms === 1000);
    assert.ok(tickIv, '1s elapsed timer must run while active Chat pane is working');
    nowMs = baseNow + 46_000;
    tickIv.fn();
    assert.equal(sbar.querySelector('.sbar-chat-left .muted').textContent, ' · Reading terminal.css · 1:04');

    // Queue follow-up updates the queued chip immediately.
    const input = doc.querySelector('.chat-input');
    input.value = 'follow-up 1';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    input.value = 'follow-up 2';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    assert.equal(sbar.querySelector('.sbar-chat-queued').hidden, false);
    assert.equal(sbar.querySelector('.sbar-chat-queued').textContent, '2 queued');

    // Hiding document stops timer and marks sync Paused; showing restores Live.
    Object.defineProperty(w.document, 'hidden', { configurable: true, value: true });
    Object.defineProperty(w.document, 'visibilityState', { configurable: true, value: 'hidden' });
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    assert.equal(tickIv.cleared, true, 'elapsed timer must clear when tab hides');
    assert.equal(sbar.querySelector('.sbar-chat-sync').textContent, 'Paused', 'sync chip must show Paused while tab is hidden');
    assert.equal(sbar.querySelector('.sbar-chat-sync').classList.contains('chip-bad'), true, 'sync chip must use paused style while tab is hidden');
    Object.defineProperty(w.document, 'hidden', { configurable: true, value: false });
    Object.defineProperty(w.document, 'visibilityState', { configurable: true, value: 'visible' });
    w.document.dispatchEvent(new w.Event('visibilitychange'));
    assert.equal(sbar.querySelector('.sbar-chat-sync').textContent, 'Live', 'sync chip must return to Live when tab is visible');

    // Switching to Terminal restores Terminal #sbar and keeps End wired to End modal.
    doc.querySelector('#view-toggle button[data-view-mode="terminal"]').click();
    await settle();
    assert.equal(sbar.classList.contains('sbar-chat'), false, 'Terminal mode must remove .sbar-chat');
    assert.equal(sbar.getAttribute('role'), null);
    assert.equal(endBtn.closest('.sbar-group') !== null, true, 'End button returns to terminal .sbar-group');
    assert.equal(intervals.some((r) => !r.cleared && r.ms === 1000), false, 'timer must stop in Terminal mode');
    endBtn.click();
    assert.equal(doc.getElementById('modal-end').hidden, false, 'End button must still open End modal');
    doc.getElementById('end-cancel').click();

    // Switching to a plain shell stays in Terminal #sbar; returning to Chat Done shows relative age.
    session.agentState = 'done';
    session.agentNote = '';
    session.agentDoneAt = new Date(nowMs - 14_000).toISOString();
    doc.querySelector('#srail-list .sitem[data-session-id="ct-sh-sbar"]').click();
    await settle();
    assert.equal(sbar.classList.contains('sbar-chat'), false, 'shell session must stay in Terminal #sbar');
    doc.querySelector('#srail-list .sitem[data-session-id="ct-sbar"]').click();
    await settle();
    doc.querySelector('#view-toggle button[data-view-mode="chat"]').click();
    await settle();
    assert.equal(sbar.querySelector('.sbar-chat-left .dot').className, 'dot dot-done');
    assert.equal(sbar.querySelector('.sbar-chat-left strong').textContent, 'Done');
    assert.equal(sbar.querySelector('.sbar-chat-left .muted').textContent, ' · 14s ago');

    // Bug it catches (#4762): after the minute the line dropped the time, or kept the time of the change for hours.
    for (const socket of page.sockets) socket.open();
    await settle();
    const activityPoll = intervals.find((r) => !r.cleared && r.ms === 5000);
    session.agentState = 'idle';
    for (const [ageMs, text] of [[75_000, ' · 1m ago'], [50 * 60_000, ' · 50m ago']]) {
      nowMs = Date.parse(session.agentDoneAt) + ageMs;
      activityPoll.fn();
      await settle();
      assert.equal(sbar.querySelector('.sbar-chat-left .dot').className, 'dot dot-ok dot-idle');
      assert.equal(sbar.querySelector('.sbar-chat-left strong').textContent, 'Idle');
      assert.equal(sbar.querySelector('.sbar-chat-left .muted').textContent, text);
    }
    // Bug it catches (#4762): a build host's clock that is ten minutes ahead gave "0s ago" for a turn of two minutes ago.
    session.agentDoneAt = new Date(nowMs + 8 * 60_000).toISOString();
    session.agentDoneSince = new Date(nowMs - 2 * 60_000).toISOString();
    activityPoll.fn();
    await settle();
    assert.equal(sbar.querySelector('.sbar-chat-left .muted').textContent, ' · 2m ago');
    timers.flush(0);
  } finally {
    Date.now = origNow;
    page.close();
  }
});

// A connected Chat session ct-late, with the server's rows (sessions), the clock and the activity poll in the case's hands.
async function withReportedTurns(fields, run) {
  const sessions = [
    sessionRow({ id: 'ct-late', cli: 'claude', agentState: 'working', chatSupported: true, ...fields }),
    sessionRow({ id: 'ct-other', cli: 'claude', agentState: 'idle', chatSupported: true }),
  ];
  const origNow = Date.now;
  const clock = { ms: Date.parse('2026-12-29T12:00:00Z') };
  const rows = () => sessions.map(s => ({ ...s }));
  // The server's cache, as in term_status_read(): keep() is another tab's poll.
  const server = { kept: null, keep: () => { server.kept = rows(); } };
  const serverRows = url => (!url.includes('&fresh=1') && server.kept) || rows();
  let poll;
  let page;
  Date.now = () => clock.ms;
  try {
    page = await bootTerminalPage({
      width: 1280,
      fetchHandler: (url, opts) => {
        if (url.startsWith('/api/terms?state=1')) return jsonResp({ doneSec: 60, sessions: serverRows(url) });
        return makeChatRouter({ sessions: rows() })(url, opts);
      },
      setup: (w) => {
        loadLinksHelper(w);
        installFakeTimers(w);
        w.Date.now = () => clock.ms;
        w.performance.now = () => 1000; // a browser that rounds its times: none of them gives the order of two events
        w.document.hasFocus = () => true;
        w.setInterval = (fn, ms) => {
          if (ms === 5000) poll = fn;
          return 1;
        };
        w.clearInterval = () => {};
        w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
      },
    });
    const { doc, adapters, sockets } = page;
    const open = async (id) => {
      doc.querySelector(`#srail-list .sitem[data-session-id="${id}"] .sitem-sel`).click();
      await settle();
    };
    await open('ct-late');
    sockets.at(-1).open();
    await settle();
    const text = sel => doc.querySelector(sel).textContent;
    await run({
      session: sessions[0], clock, server, open, poll: () => poll(),
      emit: (state, more) => adapters[0].emitProgramStatus({ state, ...more }),
      rail: () => text('.sitem[data-session-id="ct-late"] .sitem-state'),
      unread: () => Boolean(doc.querySelector('.sitem[data-session-id="ct-late"] .unread-pip')),
      chat: () => text('#sbar .sbar-chat-left strong') + text('#sbar .sbar-chat-left .muted'),
    });
  } finally {
    Date.now = origNow;
    page?.close();
  }
}

// Bug it catches: a program's report (OSC 7501) of a turn that the Board already showed as Idle brought "Finished turn"
// back until the next poll, and Chat then counted the turn's age from that report.
test('a late report of a finished turn keeps Idle and the age of the turn', () => withReportedTurns({}, async (t) => {
  t.session.agentState = 'done';
  t.session.agentDoneAt = '2026-12-29T12:00:00Z';
  await t.poll();
  assert.equal(t.rail(), 'Finished turn');
  t.clock.ms += 5.5 * 60_000;
  t.session.agentState = 'idle';
  await t.poll();
  assert.deepEqual([t.rail(), t.chat()], ['Idle', 'Idle · 5m ago'], 'before the report');
  t.emit('done');
  assert.deepEqual([t.rail(), t.chat()], ['Idle', 'Idle · 5m ago'], 'at the late report');
  await t.poll();
  assert.deepEqual([t.rail(), t.chat()], ['Idle', 'Idle · 5m ago'], 'after the next poll');
}));

// Bug it catches: late reports of both working and done kept "Finished turn" for a turn that was Idle already, as the
// next poll gave the same hook finish again and only a newer one counted.
test('late working and done reports in a single pane go back to Idle at a poll with the same hook finish', () =>
  withReportedTurns({ agentState: 'done', agentDoneAt: '2026-12-29T12:00:00Z' }, async (t) => {
    await t.poll();
    t.clock.ms += 61_000;
    t.session.agentState = 'idle';
    await t.poll();
    assert.equal(t.rail(), 'Idle', 'before the reports');
    t.emit('working');
    t.emit('done');
    await t.poll();
    assert.equal(t.rail(), 'Idle', 'after the next poll');
  }));

// Bug it catches: with the browser's rounded times, a new turn can have the same time as a late report that is Idle
// already, and it was then Idle from its start.
test('a new turn shows as finished when its time is that of a late report that is Idle', () =>
  withReportedTurns({ agentState: 'idle', agentDoneAt: '2026-12-29T11:50:00Z' }, async (t) => {
    await t.poll();
    t.emit('working');
    t.emit('done');
    await t.poll();
    assert.equal(t.rail(), 'Idle', 'the late report');
    t.emit('working');
    t.emit('done');
    assert.equal(t.rail(), 'Finished turn', 'the new turn');
  }));

// Bug it catches: a poll sent after a new turn got the rows that the server kept from before it (another tab had asked), and
// their old finish made the new turn Idle before its minute was over. With times by the browser's clock, a correction of
// that clock after the turn (moveMs) did the same, and so did times that it rounds to the same value (moveMs 0).
for (const moveMs of [0, 2000]) {
  test(`a new turn in a single pane stays finished when the server has rows from before it, clock +${moveMs} ms`, () =>
    withReportedTurns({ agentState: 'idle', agentDoneAt: '2026-12-29T11:50:00Z' }, async (t) => {
      await t.poll();
      t.server.keep();
      t.emit('working');
      t.emit('done');
      Object.assign(t.session, { agentState: 'done', agentDoneAt: '2026-12-29T12:00:00Z' });
      t.clock.ms += moveMs;
      await t.poll();
      assert.equal(t.rail(), 'Finished turn', 'after the poll');
    }));
}

// Bug it catches: the answer to a poll that was sent before a new turn still had the finish of the turn before it, and it
// made the new turn Idle before its minute was over. With the browser's rounded times, the poll and the report can have
// the same time (moveMs 0), and the poll then counted as the later one.
for (const moveMs of [0, 1000]) {
  test(`a new turn in a single pane stays finished when the answer of an earlier poll comes after it, clock +${moveMs} ms`, () =>
    withReportedTurns({ agentState: 'idle', agentDoneAt: '2026-12-29T11:50:00Z' }, async (t) => {
      await t.poll();
      const answer = t.poll(); // The server's rows are read at this call, and the page gets them at the await.
      t.clock.ms += moveMs;
      t.emit('working');
      t.emit('done');
      await answer;
      assert.equal(t.rail(), 'Finished turn', 'after the earlier answer');
      Object.assign(t.session, { agentState: 'done', agentDoneAt: '2026-12-29T12:00:01Z' });
      t.clock.ms += 5000;
      await t.poll();
      assert.equal(t.rail(), 'Finished turn', 'after the next poll');
    }));
}

// Bug it catches: the page dropped a second "done" in a row, so the turn of the other pane got no "Finished turn" and no
// unread mark. With a title of its own it was stored, but it kept the finish time of the turn before it.
for (const [title, label] of [['the same title', undefined], ['another title', 'tests']]) {
  test(`a split session shows a second turn reported only as done with ${title}`, () =>
    withReportedTurns({ paneCount: 2, agentState: 'idle' }, async (t) => {
      t.emit('done'); // The session is in view, so this turn is read.
      t.clock.ms += 61_000;
      await t.poll();
      await t.open('ct-other');
      assert.deepEqual([t.rail(), t.unread()], ['Idle', false]);
      // The removal of another program's report leaves this old one as the newest: no new turn.
      t.emit('done', { removed: true });
      assert.deepEqual([t.rail(), t.unread()], ['Idle', false], 'after a removal');
      t.emit('done', { label });
      assert.deepEqual([t.rail(), t.unread()], ['Finished turn', true], 'at the second report');
      await t.poll();
      assert.deepEqual([t.rail(), t.unread()], ['Finished turn', true], 'after the next poll');
    }));
}

// Bug it catches: the idle row of a pane that finished before took the place of a new turn that only the program in
// another pane reported, so "Finished turn" and its unread mark went at the next poll. The same when the first pane
// finishes while the other one works.
for (const [when, firstEnd] of [['before', '2026-12-29T11:50:00Z'], ['during', '2026-12-29T11:58:30Z']]) {
  test(`a split session keeps a reported turn when another pane finished ${when} it`, () =>
    withReportedTurns({ paneCount: 2, agentState: 'idle', agentDoneAt: '2026-12-29T11:50:00Z' }, async (t) => {
      await t.poll();
      t.emit('working');
      t.session.agentDoneAt = firstEnd;
      await t.poll(); // The session is in view, so the first pane's turn is read.
      await t.open('ct-other');
      assert.equal(t.unread(), false);
      t.emit('done');
      await t.poll();
      assert.deepEqual([t.rail(), t.unread()], ['Finished turn', true]);
      t.clock.ms += 61_000;
      await t.poll();
      assert.deepEqual([t.rail(), t.unread()], ['Idle', true]);
    }));
}

// Bug it catches: a report that came between the hook's finish and the poll with it kept Chat's age at the report's time.
// And the poll with the hook's time must not show a turn as unread that the owner saw finish.
test('Chat counts from the finish that the hook gave, when the report came first to the page', () =>
  withReportedTurns({}, async (t) => {
    const start = t.clock.ms;
    t.emit('working');
    t.clock.ms = start + 4000;
    t.emit('done');
    await t.open('ct-other');
    t.session.agentState = 'done';
    t.session.agentDoneAt = '2026-12-29T12:00:01Z';
    t.clock.ms = start + 5000;
    await t.poll();
    assert.deepEqual([t.rail(), t.unread()], ['Finished turn', false]);
    await t.open('ct-late');
    t.session.agentState = 'idle';
    t.clock.ms = start + 65_000;
    await t.poll();
    t.clock.ms = start + 121_000;
    await t.poll();
    assert.equal(t.chat(), 'Idle · 2m ago');
  }));

// Bug it catches: in a split session, the end of a pane's turn that was already read and Idle was taken for the end of a
// turn that another pane reported with "done" alone, so the rail stayed Idle and the new turn got no unread mark. The same
// when the hooks gave an old finish for each pane. A late report of a read turn looks the same, so it shows as new too.
for (const [panes, agentMoreDone] of [['one pane', undefined], ['each pane', [{ agentDoneAt: '2026-12-29T11:50:00Z' }]]]) {
  test(`a split session shows a turn reported only as done when the hooks gave an old finish for ${panes}`, () =>
    withReportedTurns({ paneCount: 2, agentState: 'done', agentDoneAt: '2026-12-29T12:00:00Z', agentMoreDone }, async (t) => {
      await t.poll(); // The session is in view, so each turn so far is read.
      t.clock.ms += 61_000;
      t.session.agentState = 'idle';
      await t.poll();
      await t.open('ct-other');
      assert.deepEqual([t.rail(), t.unread()], ['Idle', false]);
      t.emit('done');
      assert.deepEqual([t.rail(), t.unread()], ['Finished turn', true], 'at the report');
      await t.poll();
      assert.deepEqual([t.rail(), t.unread()], ['Finished turn', true], 'after the next poll');
    }));
}

// A split session whose pane A finished at 12:00 and pane B at 11:59. closeA leaves B, with its older finish.
const twoEnds = {
  paneCount: 2, agentState: 'idle', agentDoneAt: '2026-12-29T12:00:00Z', agentMoreDone: [{ agentDoneAt: '2026-12-29T11:59:00Z' }],
};
const closeA = session => Object.assign(session, { paneCount: undefined, agentDoneAt: '2026-12-29T11:59:00Z', agentMoreDone: undefined });

// Bug it catches: when a pane closed, the older hook finish of the pane that stayed was taken for the end of its newer
// reported turn, so Chat's age went from 1m to 3m.
test('Chat keeps the age of a reported turn when the other pane closes', () => withReportedTurns(twoEnds, async (t) => {
  const start = t.clock.ms;
  await t.poll();
  t.emit('working');
  t.clock.ms = start + 60_000;
  t.emit('done');
  t.emit('idle');
  closeA(t.session);
  t.clock.ms = start + 120_000;
  await t.poll();
  assert.equal(t.chat(), 'Idle · 1m ago');
}));

// Bug it catches: when a pane closed while the other one worked, the older hook finish of that one was taken for the end
// of the turn that ran, so the rail showed Idle at the report or at the next poll, not "Finished turn".
test('a reported turn shows as finished when the other pane closed while it ran', () => withReportedTurns(twoEnds, async (t) => {
  await t.poll();
  t.emit('working');
  closeA(t.session);
  await t.poll();
  t.emit('done');
  assert.equal(t.rail(), 'Finished turn', 'at the report');
  await t.poll();
  assert.equal(t.rail(), 'Finished turn', 'after the next poll');
}));

// Bug it catches: when the program reported Idle after its finished turn, Chat counted the age from the time the report
// of the finish came, not from the hook's finish. The same after a next turn that was interrupted, so it has no finish.
test('Chat keeps counting from the finish that the hook gave when the program reports Idle', () =>
  withReportedTurns({}, async (t) => {
    const start = t.clock.ms;
    t.emit('working');
    t.clock.ms = start + 4000;
    t.emit('done');
    t.session.agentState = 'done';
    t.session.agentDoneAt = '2026-12-29T12:00:01Z';
    t.clock.ms = start + 5000;
    await t.poll();
    t.emit('idle');
    t.session.agentState = 'idle';
    t.clock.ms = start + 121_000;
    await t.poll();
    assert.equal(t.chat(), 'Idle · 2m ago');
    t.emit('working');
    t.emit('idle');
    assert.equal(t.chat(), 'Idle · 2m ago', 'after an interrupted turn');
  }));

// Bug it catches (#4630, #4661): empty incremental /chat polls wiped cached usage, absent usage rendered an empty bar,
// warn/bad thresholds (>= 65% / >= 80%) failed to highlight the meter, or missing/exceeded windows still showed a red 100% bar.
test('Option A caches usage across empty incremental polls, omits meter when absent, and applies warn/bad thresholds', async () => {
  const session = sessionRow({ id: 'ct-ctx', cli: 'antigravity', model: '', effort: '', mode: '', agentState: 'working', chatSupported: true });
  const replies = [
    { source: 'antigravity', cursor: 'c1', reset: false, events: [] },
    { source: 'antigravity', cursor: 'c2', reset: false, usage: { tokens: 144_000, limit: 200_000, pct: 72 }, events: [] },
    { source: 'antigravity', cursor: 'c3', reset: false, events: [] },
    { source: 'antigravity', cursor: 'c4', reset: false, usage: { tokens: 172_000, limit: 200_000, pct: 86 }, events: [] },
    { source: 'antigravity', cursor: 'c5', reset: false, usage: { tokens: 245_500, limit: null, pct: null }, events: [] },
    { source: 'antigravity', cursor: 'c6', reset: false, usage: { tokens: 250_000, limit: 200_000, pct: 100 }, events: [] },
    { source: 'antigravity', cursor: 'c7', reset: false, usage: { tokens: 229_745, limit: 1_000_000, pct: 23 }, events: [] },
    { source: 'antigravity', cursor: 'c8', reset: false, usage: { tokens: 100_000, limit: 200_000, pct: 50 }, events: [] },
    { source: 'antigravity', cursor: 'c9', reset: true, events: [] },
  ];
  let timers;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({ sessions: [session], chatReplies: replies }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { doc } = page;
    const sbar = doc.getElementById('sbar');
    doc.querySelector('#srail-list .sitem[data-session-id="ct-ctx"]').click();
    await settle();
    await settle();

    // Absent usage omits context meter; with no known model or effort, that part is hidden.
    assert.equal(sbar.querySelector('.sbar-chat-model-wrap').hidden, true);
    assert.equal(sbar.querySelector('.sbar-chat-mode').hidden, true);
    assert.equal(sbar.querySelector('.sbar-chat-ctx').hidden, true, 'meter must be omitted when usage is absent');

    const firePoll = async () => {
      const t = timers.timers.find((r) => !r.cleared && !r.ran && r.ms === 1500);
      assert.ok(t, 'working poll timer must be scheduled');
      t.ran = true;
      t.fn();
      await settle();
      await settle();
    };

    // 72% -> warn bar.
    await firePoll();
    assert.equal(sbar.querySelector('.sbar-chat-ctx').hidden, false);
    assert.equal(sbar.querySelector('.ctx-fill').className, 'ctx-fill warn');
    assert.equal(sbar.querySelector('.ctx-fill').style.width, '72%');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-txt').classList.contains('muted'), true);

    // Empty incremental poll without usage keeps cached 72%.
    await firePoll();
    assert.equal(sbar.querySelector('.sbar-chat-ctx').hidden, false, 'empty poll must keep cached usage');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-pct').textContent, '72%');

    // 86% -> bad bar + bad text.
    await firePoll();
    assert.equal(sbar.querySelector('.ctx-fill').className, 'ctx-fill bad');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-txt').classList.contains('ctx-bad-txt'), true);
    assert.equal(sbar.querySelector('.sbar-chat-ctx-detail').textContent, ' · 172k / 200k');

    // No window -> tokens only, no bar, no percentage, no red bar/text.
    await firePoll();
    assert.equal(sbar.querySelector('.sbar-chat-ctx').hidden, false);
    assert.equal(sbar.querySelector('.ctx-track').hidden, true);
    assert.equal(sbar.querySelector('.ctx-fill').className, 'ctx-fill');
    assert.equal(sbar.querySelector('.ctx-fill').style.width, '0%');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-txt').classList.contains('ctx-bad-txt'), false);
    assert.equal(sbar.querySelector('.sbar-chat-ctx-txt').classList.contains('muted'), true);
    assert.equal(sbar.querySelector('.sbar-chat-ctx-pct').textContent, '246k tokens');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-detail').hidden, true);

    // Tokens above window -> tokens only, no bar, no percentage, never capped at 100%.
    await firePoll();
    assert.equal(sbar.querySelector('.sbar-chat-ctx').hidden, false);
    assert.equal(sbar.querySelector('.ctx-track').hidden, true);
    assert.equal(sbar.querySelector('.ctx-fill').className, 'ctx-fill');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-txt').classList.contains('ctx-bad-txt'), false);
    assert.equal(sbar.querySelector('.sbar-chat-ctx-pct').textContent, '250k tokens');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-detail').hidden, true);

    // 229,745 / 1,000,000 -> 23% ok bar.
    await firePoll();
    assert.equal(sbar.querySelector('.ctx-track').hidden, false);
    assert.equal(sbar.querySelector('.ctx-fill').className, 'ctx-fill');
    assert.equal(sbar.querySelector('.ctx-fill').style.width, '23%');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-pct').textContent, '23%');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-detail').textContent, ' · 230k / 1M');

    // 100,000 / 200,000 -> 50% ok bar.
    await firePoll();
    assert.equal(sbar.querySelector('.ctx-track').hidden, false);
    assert.equal(sbar.querySelector('.ctx-fill').className, 'ctx-fill');
    assert.equal(sbar.querySelector('.ctx-fill').style.width, '50%');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-pct').textContent, '50%');
    assert.equal(sbar.querySelector('.sbar-chat-ctx-detail').textContent, ' · 100k / 200k');

    // Reset without usage clears cached usage and hides meter.
    await firePoll();
    assert.equal(sbar.querySelector('.sbar-chat-ctx').hidden, true, 'reset without usage must clear cached meter');
  } finally {
    page.close();
  }
});

// Bug it catches (#4761): the line read only the launch picks, so a default session had no model, a new answer's model did
// not show, and an old effort stayed beside a model that has none.
test('Chat status line shows the running model and effort, in full and short, with the launch picks before the first answer', async () => {
  const session = sessionRow({ id: 'ct-run', cli: 'claude', model: 'claude-sonnet-5-6', effort: 'high', agentState: 'working', chatSupported: true });
  const reply = (cursor, extra) => ({ source: 'claude', cursor, reset: false, events: [], ...extra });
  let timers;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({
      sessions: [session],
      chatReplies: [
        reply('c1'),
        reply('c2', { model: 'claude-opus-5-6', effort: 'medium' }),
        reply('c3'),
        reply('c4', { model: 'claude-haiku-5-5' }),
        reply('c5', { reset: true }),
      ],
    }),
    setup: (w) => {
      loadLinksHelper(w);
      timers = installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-run"]').click();
    await settle();
    await settle();
    const wrap = doc.querySelector('#sbar .sbar-chat-model-wrap');
    const textOf = (kind) => ['model', 'effort'].map((part) => wrap.querySelector(`.sbar-chat-${part}${kind}`).textContent).join('');
    const firePoll = async () => {
      const t = timers.timers.find((r) => !r.cleared && !r.ran && r.ms === 1500);
      assert.ok(t, 'working poll timer must be scheduled');
      t.ran = true;
      t.fn();
      await settle();
      await settle();
    };
    const shows = (full, short, why) => {
      assert.deepEqual([textOf(''), textOf('-short')], [full, short], why);
      assert.deepEqual([wrap.title, wrap.getAttribute('aria-label')], [full, full], `${why}: tooltip and label`);
      assert.equal(wrap.hidden, false, why);
    };

    shows('claude-sonnet-5-6 · high', 'Sonnet 5.6 · high', 'launch picks before the first answer');
    await firePoll();
    shows('claude-opus-5-6 · medium', 'Opus 5.6 · med', 'the running pair replaces the launch picks');
    await firePoll();
    shows('claude-opus-5-6 · medium', 'Opus 5.6 · med', 'a poll with no answer keeps the pair');
    await firePoll();
    shows('claude-haiku-5-5', 'Haiku 5.5', 'a model with no effort shows alone');
    await firePoll();
    shows('claude-sonnet-5-6 · high', 'Sonnet 5.6 · high', 'a reset with no answer goes back to the launch picks');
  } finally {
    page.close();
  }
});

// Bug it catches (#4630): wrong breakpoints hid effort/Live at 721-820px via global .hide-phone,
// dropped .sbar-hide-phone/.sbar-hide-tablet from rendered Option A items, or pushed files over 1000 lines.
// jsdom does not evaluate CSS media queries, so apply cssAt(width, sheet) in a <style> element and check computed display on rendered nodes.
test('Option A responsive rules match mockup at 390px, 660px, and 1280px and keep terminal-chrome.js and terminal-chat.js <= 1000 lines', async () => {
  const sheet = readDash('terminal.css');
  const session = sessionRow({
    id: 'ct-resp',
    cli: 'claude',
    model: '',
    effort: '',
    mode: 'read-only',
    agentState: 'working',
    agentNote: 'Checking layout',
    chatSupported: true,
  });
  let turnPhone = null;
  const page = await bootTerminalPage({
    width: 1280,
    parentUrl: 'https://localhost:8443/?tab=terminal',
    fetchHandler: makeChatRouter({
      sessions: [session],
      chatReplies: [{ source: 'claude', cursor: 'c1', reset: false, model: 'claude-opus-5-6', effort: 'medium', usage: { tokens: 76_000, limit: 200_000, pct: 38 }, events: [] }],
    }),
    setup: (w) => {
      // The Board's page has the shape of the phone. The terminal's frame in it is always wider than high here.
      const screen = Object.assign(new w.parent.EventTarget(), { matches: false });
      w.parent.matchMedia = (q) => (q === '(orientation: portrait)' ? screen : Object.assign(new w.parent.EventTarget(), { matches: false }));
      w.matchMedia = () => Object.assign(new w.EventTarget(), { matches: false });
      turnPhone = (width, height) => {
        screen.matches = height >= width;
        screen.dispatchEvent(new w.parent.Event('change'));
      };
      loadLinksHelper(w);
      installFakeTimers(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-resp"]').click();
    await settle();
    await settle();

    const sbar = doc.getElementById('sbar');
    assert.equal(sbar.classList.contains('sbar-chat'), true);
    const effort = sbar.querySelector('.sbar-chat-effort');
    const sync = sbar.querySelector('.sbar-chat-sync');
    const mode = sbar.querySelector('.sbar-chat-mode');
    const ctxDetail = sbar.querySelector('.sbar-chat-ctx-detail');
    const model = sbar.querySelector('.sbar-chat-model');
    const modelShort = sbar.querySelector('.sbar-chat-model-short');
    const effortShort = sbar.querySelector('.sbar-chat-effort-short');
    const ctx = sbar.querySelector('.sbar-chat-ctx');
    const ctxPct = sbar.querySelector('.sbar-chat-ctx-pct');
    const endBtn = doc.getElementById('btn-sbar-end');

    const style = doc.createElement('style');
    doc.head.appendChild(style);
    const displayAt = (width, el) => {
      style.textContent = cssAt(width, sheet);
      return w.getComputedStyle(el).display;
    };

    for (const width of [390, 660]) {
      assert.equal(displayAt(width, model), 'none', `${width}px must hide the full model`);
      assert.equal(displayAt(width, effort), 'none', `${width}px must hide the full effort`);
      assert.equal(displayAt(width, sync), 'none', `${width}px must hide Live chip`);
      assert.equal(displayAt(width, mode), 'none', `${width}px must hide mode chip`);
      assert.equal(displayAt(width, ctxDetail), 'none', `${width}px must hide token totals`);
      assert.notEqual(displayAt(width, modelShort), 'none', `${width}px must show the short model`);
      assert.notEqual(displayAt(width, effortShort), 'none', `${width}px must show the short effort`);
      assert.notEqual(displayAt(width, ctx), 'none', `${width}px must keep context meter visible`);
      assert.notEqual(displayAt(width, ctxPct), 'none', `${width}px must keep context percent visible`);
      assert.notEqual(displayAt(width, endBtn), 'none', `${width}px must keep End visible`);
    }

    assert.notEqual(displayAt(760, effort), 'none', '760px must keep effort visible');
    assert.notEqual(displayAt(760, sync), 'none', '760px must keep Live chip visible');
    assert.equal(displayAt(760, mode), 'none', '760px must hide mode chip');
    assert.equal(displayAt(760, ctxDetail), 'none', '760px must hide token totals');

    for (const el of [effort, sync, mode, ctxDetail, model, ctx, ctxPct, endBtn]) {
      assert.notEqual(displayAt(1280, el), 'none', `1280px must show ${el.className || el.id}`);
    }
    for (const el of [modelShort, effortShort]) assert.equal(displayAt(1280, el), 'none', `1280px must hide ${el.className}`);

    // Bug (#4761): a touch screen under 500 px high hid the whole line at 390 px. An alert then lies over the line, not at
    // the top of the page, and the phone's keyboard still hides the line.
    // cssAt() reads only widths, so the features of a short touch screen become true ones, and portrait, which the sheet
    // would measure in the frame, a false one.
    const shortTouchAt = (width, height) => {
      turnPhone(width, height);
      style.textContent = cssAt(width, sheet.replaceAll(/\(pointer: coarse\)|\(max-height: 499px\)/g, '(min-width: 0px)')
        .replaceAll('(orientation: portrait)', '(max-width: 0px)'));
    };
    const shown = (el) => w.getComputedStyle(el).display;
    const alertPlace = () => {
      const line = w.getComputedStyle(doc.getElementById('sbar-alert'));
      return [w.getComputedStyle(sbar.parentElement).position, line.top, line.width];
    };
    // Bug: on an upright 390x420 phone the Board's header leaves a frame wider than high, and the line hid as if on its side.
    shortTouchAt(390, 420);
    for (const el of [sbar, modelShort, effortShort, ctx]) assert.notEqual(shown(el), 'none', `390x420 touch must show ${el.className}`);
    assert.deepEqual(alertPlace(), ['relative', '0px', 'auto']);
    // Bug: a narrow phone on its side also got the line back, and its alerts moved from the top of the messages to the bottom.
    shortTouchAt(480, 320);
    assert.equal(shown(sbar), 'none', '480x320 touch must hide the line');
    assert.deepEqual(alertPlace(), ['static', '32px', '100%'], '480x320 touch must keep the alert at the top');
    doc.getElementById('term-shell').classList.add('keyboard-open');
    shortTouchAt(390, 420);
    assert.equal(shown(sbar), 'none', 'an open keyboard hides the line');
  } finally {
    page.close();
  }

  for (const rel of ['terminal-chrome.js', 'terminal-chat.js']) {
    const text = readDash(rel);
    const lines = text.split('\n').length - (text.endsWith('\n') ? 1 : 0);
    assert.ok(lines <= 1000, `${rel} must stay <= 1000 lines (got ${lines})`);
  }
});

// Bug it catches (#4641 D1/D2/D3/D4): follow stopped above the end when inner content grew after draw;
// reading back jumped when content above changed height or a fold toggled; bare scroll events detached follow;
// sending a message did not return to the end.
test('Chat pins inner content growth, anchors reading position and folds, requires user upward action, and returns to end on send', async () => {
  const css = readDash('terminal.css');
  assert.match(css, /\.chat-stream\s*\{[^}]*overflow-anchor:\s*none;/, '.chat-stream must set overflow-anchor: none');

  let roCb = null;
  const observed = [];
  const sessions = [sessionRow({ id: 'ct-4641', cli: 'claude', label: 'scroll-fix', agentState: 'idle' })];
  const events = [
    { id: 'u1', kind: 'user', text: 'first question' },
    { id: 't1', kind: 'tool', tool: 'Read', stepKind: 'read', label: 'Read a.js', status: 'ok', output: 'line 1\nline 2' },
    { id: 'a1', kind: 'assistant', text: 'reading target message' },
    { id: 'a2', kind: 'assistant', text: 'latest message' },
  ];
  const page = await bootTerminalPage({
    width: 669,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%9', cursor: 'c1', reset: false, events }],
      onSend: () => jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%9' }),
    }),
    setup: (w) => {
      loadLinksHelper(w);
      w.ResizeObserver = class {
        constructor(fn) { roCb = fn; }
        observe(el) { observed.push(el); }
        disconnect() {}
      };
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-4641"]').click();
    await settle();
    await settle();

    const stream = doc.querySelector('.pane[data-session-id="ct-4641"] .chat-stream');
    const inner = stream.querySelector('.chat-stream-inner');
    const latest = doc.querySelector('.pane[data-session-id="ct-4641"] .chat-latest-btn');
    assert.ok(inner, '.chat-stream must wrap messages in .chat-stream-inner');
    assert.equal(stream.children.length, 1);
    assert.equal(stream.firstElementChild, inner);
    assert.ok(observed.includes(stream), 'ResizeObserver must watch .chat-stream');
    assert.ok(observed.includes(inner), 'ResizeObserver must watch .chat-stream-inner');

    let ch = 951;
    let sh = 3000;
    let ih = 2976;
    let st = sh - ch;
    Object.defineProperties(stream, {
      clientHeight: { configurable: true, get: () => ch },
      clientWidth: { configurable: true, get: () => 654 },
      offsetWidth: { configurable: true, get: () => 669 },
      scrollHeight: { configurable: true, get: () => sh },
      scrollTop: { configurable: true, get: () => st, set: (v) => { st = Math.max(0, Math.min(sh - ch, v)); } },
    });
    Object.defineProperty(inner, 'offsetHeight', { configurable: true, get: () => ih });
    stream.getBoundingClientRect = () => ({ left: 0, right: 669, top: 100, bottom: 1051, width: 669, height: ch });

    const u1 = inner.querySelector('[data-ev-id="u1"]');
    const a1 = inner.querySelector('[data-ev-id="a1"]');
    const runFold = inner.querySelector('details.chat-run-fold');
    const runSum = runFold.querySelector('summary');
    const a2 = inner.querySelector('[data-ev-id="a2"]');
    let aboveShift = 0;
    let foldOffset = 220;
    u1.getBoundingClientRect = () => ({ top: 100 - st, bottom: 100 + 200 - st, height: 200 });
    runFold.getBoundingClientRect = () => ({ top: 100 + foldOffset, bottom: 100 + foldOffset + 32, height: 32 });
    // Anchor message starts at +94 px below stream.top when st = 1500.
    a1.getBoundingClientRect = () => ({ top: 100 + 94 + aboveShift - (st - 1500), bottom: 100 + 94 + aboveShift - (st - 1500) + 120, height: 120 });
    a2.getBoundingClientRect = () => ({ top: 100 + 500 + aboveShift, bottom: 100 + 620 + aboveShift, height: 120 });

    // Establish baseline at end.
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '1');
    assert.equal(st, 2049);

    // Bug it catches (F1): with follow on, content growth within TAIL_THRESHOLD_PX (20 px)
    // before a queued scroll event recorded the new height without scrolling so ResizeObserver skipped it.
    sh = 3020;
    ih = 2996;
    assert.ok(roCb);
    stream.dispatchEvent(new w.Event('scroll'));
    roCb();
    assert.equal(stream.dataset.tailFollow, '1');
    assert.equal(st, 2069, 'inner growth of 20 px within tail threshold must pin view to the new end');
    assert.equal(latest.hidden, true);

    // D1: With follow on, inner content grows to 3230 px with no new message -> ends at bottom
    // even when a queued scroll event arrives before ResizeObserver.
    sh = 3230;
    ih = 3206;
    stream.dispatchEvent(new w.Event('scroll'));
    roCb();
    assert.equal(stream.dataset.tailFollow, '1');
    assert.equal(st, 2279, 'inner growth of 230 px must pin view to the new end');
    assert.equal(latest.hidden, true);

    // D3: Bare scroll event with smaller scrollTop and no user action leaves follow on.
    st = 1500;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '1', 'bare scroll up without user action must leave follow on');
    assert.equal(latest.hidden, true);

    // D3: Touch move up (finger dragged down) + scroll ends follow.
    userTouchMove(w, stream, 400, 480);
    st = 1500;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '0', 'touch move up must end follow');
    assert.equal(latest.hidden, false);

    // D2: With follow off, content above shrinks by 134 px (a1 moves 94 -> -40) -> a1 stays at 94 px,
    // even when a queued scroll event arrives before ResizeObserver during active userMoveUntil.
    assert.equal(a1.getBoundingClientRect().top - stream.getBoundingClientRect().top, 94);
    aboveShift = -134;
    sh = 3096;
    ih = 3072;
    stream.dispatchEvent(new w.Event('scroll'));
    roCb();
    assert.equal(st, 1366, 'scrollTop must drop by 134 px when content above shrinks by 134 px');
    assert.equal(a1.getBoundingClientRect().top - stream.getBoundingClientRect().top, 94, 'first visible message must stay at 94 px');

    // Fold opened by user keeps its own summary line in place.
    runSum.dispatchEvent(new w.MouseEvent('click', { bubbles: true }));
    runFold.open = true;
    foldOffset = 260;
    sh = 3200;
    ih = 3176;
    runFold.dispatchEvent(new w.Event('toggle'));
    assert.equal(st, 1406, 'opening a fold must shift scrollTop so the fold stays at its line');

    // Return from background with follow off keeps reading position; with follow on scrolls to end.
    Object.defineProperty(doc, 'hidden', { configurable: true, get: () => false });
    Object.defineProperty(doc, 'visibilityState', { configurable: true, get: () => 'visible' });
    doc.dispatchEvent(new w.Event('visibilitychange'));
    assert.equal(st, 1406, 'return from background must keep scrolled-up reading position');

    // D4: Sending a message while follow is off puts the view at the end.
    const input = doc.querySelector('.chat-input');
    input.value = 'follow-up';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    await settle();
    assert.equal(stream.dataset.tailFollow, '1', 'sending a message must resume follow');
    assert.equal(latest.hidden, true);
    assert.equal(st, sh - ch, 'after a sent message the view must be at the end');

    // ArrowUp inside composer must NOT detach follow.
    input.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }));
    st = 1500;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '1', 'ArrowUp inside composer must not detach follow');

    // Scrollbar click/drag release before async scroll still detaches follow (E2).
    const sbDown = new w.MouseEvent('mousedown', { bubbles: true, clientX: 660, clientY: 500 });
    stream.dispatchEvent(sbDown);
    w.dispatchEvent(new w.MouseEvent('mouseup'));
    st = 1500;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '0', 'scrollbar track click/fast drag up must end follow');

    // Slow scrollbar drag (> USER_SCROLL_INTENT_MS) whose release precedes async scroll also detaches follow.
    st = sh - ch;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '1');
    // Bug it catches (F2): overriding Node's Date.now instead of jsdom's w.Date.now left
    // onBarDown's userUpUntil active across fakeNow += 1500, hiding a missing markUserUp on mouseup.
    const origNow = w.Date.now;
    try {
      let fakeNow = origNow();
      w.Date.now = () => fakeNow;
      stream.dispatchEvent(new w.MouseEvent('mousedown', { bubbles: true, clientX: 660, clientY: 500 }));
      fakeNow += 1500;
      w.dispatchEvent(new w.MouseEvent('mouseup'));
      st = 1500;
      stream.dispatchEvent(new w.Event('scroll'));
      assert.equal(stream.dataset.tailFollow, '0', 'slow scrollbar drag release before async scroll must end follow');
    } finally {
      w.Date.now = origNow;
    }

    // Come back to end, switch Term -> Chat while following -> stays at end.
    st = sh - ch;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '1');
    doc.querySelector('#view-toggle button[data-view-mode="terminal"]').click();
    sh = 3400;
    ih = 3376;
    doc.querySelector('#view-toggle button[data-view-mode="chat"]').click();
    assert.equal(st, sh - ch, 'Term -> Chat with follow on must show newest message');

    // PageUp outside input detaches follow.
    doc.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'PageUp', bubbles: true }));
    st = 1500;
    stream.dispatchEvent(new w.Event('scroll'));
    assert.equal(stream.dataset.tailFollow, '0', 'PageUp outside input must end follow');

    // Return from background with follow on pins to end even when height grew while hidden.
    st = sh - ch;
    stream.dispatchEvent(new w.Event('scroll'));
    sh = 3600;
    ih = 3576;
    doc.dispatchEvent(new w.Event('visibilitychange'));
    assert.equal(st, sh - ch, 'return from background with follow on must show newest message');
  } finally {
    page.close();
  }
});

// Bug it catches (#4663 D1-D4): slash commands were not recognized/ordered by send time,
// resets kept pre-boundary accepted messages and /clear, and image-ref events could attach to pending bubbles.
test('pending helpers handle slash commands, reset boundaries, newer user events, and send-time ordering', async () => {
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeChatRouter({ sessions: [], chatReplies: [] }),
    setup: (w) => loadLinksHelper(w),
  });
  try {
    const { w, doc } = page;
    const P = w.DASH_TERM_CHAT_PENDING;
    const MD = w.DASH_TERM_CHAT_MD;

    assert.equal(P.isSlashCommand('/clear'), true);
    assert.equal(P.isSlashCommand('/new'), true);
    assert.equal(P.isSlashCommand('/model opus'), true);
    assert.equal(P.isSlashCommand('/tmp/shot.png'), false, 'file path must not be treated as a slash command');
    assert.equal(P.isSlashCommand('say /clear'), false);
    assert.equal(P.isSessionResetCommand('/clear'), true);
    assert.equal(P.isSessionResetCommand('/new'), true);
    assert.equal(P.isSessionResetCommand('/model'), false);

    // D1/D2 reset boundary: pre-reset message and accepted /clear drop; follow-up after /clear stays with cleared knownUserIds.
    const t0 = Date.parse('2026-12-30T10:00:00Z');
    const resetChat = {
      events: [{ id: 'u1', kind: 'user', text: 'new other question', ts: '2026-12-30T10:00:10Z' }],
      pending: [
        { id: 'p0', text: 'old question', accepted: true, isCommand: false, afterSessionReset: false, sentBeforeSessionReset: false, sentAtMs: t0, knownUserIds: new Set(['u1']) },
        { id: 'p1', text: '/clear', accepted: true, isCommand: true, isSessionReset: true, sentAtMs: t0 + 1000, commandTimer: 77, knownUserIds: new Set(['u1']) },
        { id: 'p2', text: 'second msg', accepted: true, isCommand: false, afterSessionReset: true, sentAtMs: t0 + 2000, knownUserIds: new Set(['u1']) },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    const cleared = [];
    assert.equal(P.reconcilePendingOnReset(resetChat, resetChat.events, (id) => cleared.push(id)), true);
    assert.deepEqual(cleared, [77], 'dropped command must clear its timer');
    assert.deepEqual(Array.from(resetChat.pending, (p) => p.id), ['p2']);
    assert.equal(resetChat.pending[0].knownUserIds.size, 0, 'kept follow-up must clear stale knownUserIds across reset');
    assert.equal(resetChat.pending[0].afterSessionReset, false, 'kept follow-up must clear afterSessionReset so a later reset can drop it');

    // Bug it catches (E4): a kept follow-up stayed immune to a second reset after a second /clear.
    resetChat.pending[0].sentBeforeSessionReset = true;
    assert.equal(P.reconcilePendingOnReset(resetChat, [{ id: 'u2', kind: 'user', text: 'later session', ts: '2026-12-30T10:01:00Z' }], () => {}), true);
    assert.equal(resetChat.pending.length, 0, 'second reset after second /clear must drop kept follow-up');

    // Bug it catches (E4): a second /clear sent before the first reset arrives must still drop the follow-up.
    const doubleClearChat = {
      events: [{ id: 'u3', kind: 'user', text: 'after double clear', ts: '2026-12-30T10:02:00Z' }],
      pending: [
        { id: 'p3', text: 'between clears', accepted: true, isCommand: false, afterSessionReset: true, sentBeforeSessionReset: true, sentAtMs: t0 + 5000, knownUserIds: new Set() },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    assert.equal(P.reconcilePendingOnReset(doubleClearChat, doubleClearChat.events, () => {}), true);
    assert.equal(doubleClearChat.pending.length, 0, 'sentBeforeSessionReset must override afterSessionReset');

    // D3 newer user event drops /model even when that event matches a following pending message.
    const cmdChat = {
      events: [
        { id: 'old-u', kind: 'user', text: 'before', ts: '2026-12-30T10:00:00Z' },
        { id: 'new-u', kind: 'user', text: 'hello', ts: '2026-12-30T10:00:06Z' },
      ],
      pending: [
        { id: 'pc', text: '/model', attachments: [], accepted: true, isCommand: true, sentAtMs: Date.parse('2026-12-30T10:00:05Z'), commandTimer: 88, knownUserIds: new Set(['old-u']) },
        { id: 'pm', text: 'hello', attachments: [], accepted: true, isCommand: false, sentAtMs: Date.parse('2026-12-30T10:00:06Z'), knownUserIds: new Set(['old-u']) },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    const clearedCmd = [];
    assert.equal(P.reconcilePending(cmdChat, (id) => clearedCmd.push(id)), true);
    assert.deepEqual(clearedCmd, [88]);
    assert.equal(cmdChat.pending.length, 0);

    // Delayed earlier user event dated before command send must not drop the command.
    const delayedChat = {
      events: [{ id: 'delayed-u', kind: 'user', text: 'earlier', ts: '2026-12-30T10:00:01Z' }],
      pending: [
        { id: 'pc2', text: '/model', attachments: [], accepted: true, isCommand: true, sentAtMs: Date.parse('2026-12-30T10:00:05Z'), knownUserIds: new Set() },
      ],
      fastPollUntil: 1,
      fastPollsLeft: 1,
    };
    assert.equal(P.reconcilePending(delayedChat), false);
    assert.equal(delayedChat.pending.length, 1);

    // D4 ordering & image-ref safety: pending message stands above later events and never steals an image-ref.
    const evs = [
      { id: 'u1', kind: 'user', text: 'first', ts: '2026-12-30T10:00:00Z' },
      { id: 'ir1', kind: 'meta', metaType: 'image-ref', images: [{ ref: 'img-1', name: 'a.png' }], ts: '2026-12-30T10:00:02Z' },
      { id: 'a1', kind: 'assistant', text: 'later reply', ts: '2026-12-30T10:00:10Z' },
    ];
    const pending = [
      { id: 'p-wait', kind: 'user', pending: true, text: 'waiting msg', sentAtMs: Date.parse('2026-12-30T10:00:05Z'), sig: 's1' },
    ];
    const frag = MD.renderEventGroups(doc, evs, { sessionId: 'ct-ord', pending });
    const kids = Array.from(frag.children);
    assert.equal(kids.length, 3);
    assert.equal(kids[0].dataset.evId, 'u1');
    assert.equal(kids[0].querySelectorAll('img').length, 1, 'image-ref must attach to u1, not pending bubble');
    assert.equal(kids[1].dataset.pendingId, 'p-wait', 'waiting message must stand above later assistant reply');
    assert.equal(kids[1].querySelectorAll('img').length, 0);
    assert.equal(kids[2].dataset.evId, 'a1');
  } finally {
    page.close();
  }
});

// Bug it catches (#4663 D1, D2, D3, D4, D6): /clear stayed below later messages while working,
// unrecorded /model stayed forever instead of expiring at 10 s, reload or failed send mishandled pending commands.
test('Chat reconciles /clear and immediate follow-up on reset, expires /model at 10s, orders waiting messages, and handles reload/failure', async () => {
  const startMs = Date.parse('2026-12-30T15:00:00.000Z');
  let nextPoll = { source: 'antigravity', paneId: '%1', cursor: 'c1', reset: false, events: [
    { id: 'u0', kind: 'user', rev: 1, text: 'initial question', ts: '2026-12-30T14:59:50.000Z' },
  ] };
  let failSend = false;
  const sent = [];
  let clock;
  const savedStorage = {};
  const session = sessionRow({ id: 'ct-4663', cli: 'antigravity', label: 'agy', agentState: 'idle', chatSupported: true });

  function installFakeClock(w, initialMs) {
    let now = initialMs;
    let nextId = 1;
    const tasks = [];
    w.Date.now = () => now;
    w.setTimeout = (fn, ms = 0) => {
      const id = nextId++;
      tasks.push({ id, fn, due: now + Number(ms), cleared: false });
      return id;
    };
    w.clearTimeout = (id) => {
      const rec = tasks.find((t) => t.id === id);
      if (rec) rec.cleared = true;
    };
    return {
      get now() { return now; },
      async advance(ms) {
        const target = now + ms;
        while (true) {
          let earliest = null;
          for (const t of tasks) {
            if (t.cleared || t.due > target) continue;
            if (!earliest || t.due < earliest.due) earliest = t;
          }
          if (!earliest) break;
          now = earliest.due;
          earliest.cleared = true;
          earliest.fn();
          await settle();
          await settle();
        }
        now = target;
        await settle();
        await settle();
      },
    };
  }

  const makePage = () => bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions: [session],
      chatReplies: [() => jsonResp(nextPoll)],
      onSend: (_url, body) => {
        if (failSend) return jsonResp({ ok: false, submitted: false, reason: 'busy' });
        sent.push(body.text);
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' });
      },
    }),
    setup: (w) => {
      loadLinksHelper(w);
      clock = installFakeClock(w, startMs);
      for (const [k, v] of Object.entries(savedStorage)) w.localStorage.setItem(k, v);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });

  const page = await makePage();
  try {
    const { w, doc, adapters, sockets } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-4663"]').click();
    await settle();
    await settle();
    sockets[0].open();

    const sendText = async (text) => {
      const input = doc.querySelector('.chat-input');
      input.value = text;
      input.dispatchEvent(new w.Event('input', { bubbles: true }));
      doc.querySelector('.chat-submit-btn').click();
      await settle();
      await settle();
    };
    const triggerPoll = async () => {
      Object.defineProperty(doc, 'hidden', { configurable: true, value: true });
      doc.dispatchEvent(new w.Event('visibilitychange'));
      Object.defineProperty(doc, 'hidden', { configurable: true, value: false });
      doc.dispatchEvent(new w.Event('visibilitychange'));
      await settle();
      await settle();
    };

    // D1: /clear shows Command with ring; reset with a later question removes /clear even while working.
    await sendText('/clear');
    let cmdBubble = doc.querySelector('.chat-ububble-command');
    assert.ok(cmdBubble, '/clear must render as a pending command bubble');
    assert.equal(cmdBubble.querySelector('.chat-pending-cmd').textContent, 'Command');
    assert.ok(cmdBubble.querySelector('.chat-pending-ring'), 'command bubble must show a small ring');
    adapters[0].emitProgramStatus({ state: 'working' });
    await settle();
    nextPoll = {
      source: 'antigravity', paneId: '%1', cursor: 'c2', reset: true,
      events: [{ id: 'u-new', kind: 'user', rev: 1, text: 'other question', ts: '2026-12-30T15:00:02.000Z' }],
    };
    await triggerPoll();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0, '/clear must disappear on reset even while working');
    assert.match(doc.querySelector('.chat-stream').textContent, /other question/);

    // D2: /clear followed immediately by a second message sends directly (not queued), survives reset, then reconciles.
    adapters[0].emitProgramStatus({ state: 'idle' });
    await settle();
    nextPoll = { source: 'antigravity', paneId: '%1', cursor: 'c2', reset: false, events: [] };
    await sendText('/clear');
    assert.equal(doc.querySelector('.chat-submit-btn').textContent, 'Send', 'slash command must not block immediate follow-up send');
    await sendText('follow up after clear');
    assert.equal(doc.querySelectorAll('.chat-queue-row').length, 0);
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 2);
    nextPoll = { source: 'antigravity', paneId: '%1', cursor: 'c3', reset: true, events: [] };
    await triggerPoll();
    const afterResetPending = [...doc.querySelectorAll('[data-pending-id]')];
    assert.equal(afterResetPending.length, 1, 'only follow-up should stay pending after reset');
    assert.match(afterResetPending[0].textContent, /follow up after clear/);
    nextPoll = {
      source: 'antigravity', paneId: '%1', cursor: 'c4', reset: false,
      events: [{ id: 'u-fu', kind: 'user', rev: 1, text: 'follow up after clear', ts: '2026-12-30T15:00:03.000Z' }],
    };
    await triggerPoll();
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 0, 'matching event must replace pending follow-up');
    assert.equal(doc.querySelectorAll('.ct-u[data-ev-id="u-fu"]').length, 1);

    // D4: ordinary waiting message stands above a transcript event dated later.
    await clock.advance(10000);
    await sendText('wait before later');
    assert.equal(doc.querySelectorAll('[data-pending-id]').length, 1, 'ordinary message must send directly into pending');
    nextPoll = {
      source: 'antigravity', paneId: '%1', cursor: 'c5', reset: false,
      events: [{ id: 'a-later', kind: 'assistant', rev: 1, text: 'later assistant note', ts: new Date(clock.now + 5000).toISOString() }],
    };
    await triggerPoll();
    const streamChildren = [...doc.querySelector('.chat-stream-inner').children].map((el) => el.textContent);
    const waitIdx = streamChildren.findIndex((t) => t.includes('wait before later'));
    const laterIdx = streamChildren.findIndex((t) => t.includes('later assistant note'));
    assert.ok(waitIdx >= 0 && laterIdx > waitIdx, `waiting message must stand above later transcript event: ${JSON.stringify(streamChildren)}`);

    // D3: unrecorded /model command stays at 9,999 ms and clears at 10,000 ms after acceptance.
    await clock.advance(10000);
    nextPoll = { source: 'antigravity', paneId: '%1', cursor: 'c6', reset: false, events: [] };
    await sendText('/model');
    assert.equal(doc.querySelectorAll('.chat-ububble-command').length, 1);
    await clock.advance(9999);
    assert.equal(doc.querySelectorAll('.chat-ububble-command').length, 1, '/model must still wait at 9,999 ms');
    await clock.advance(1);
    assert.equal(doc.querySelectorAll('.chat-ububble-command').length, 0, '/model must disappear at 10,000 ms');

    // D6: failed immediate send removes pending command and restores text to composer.
    failSend = true;
    await sendText('/model sonnet');
    assert.equal(doc.querySelectorAll('.chat-ububble-command').length, 0, 'failed send must remove pending command');
    assert.equal(doc.querySelector('.chat-input').value, '/model sonnet', 'failed send must restore text to composer');
    failSend = false;

    // Leave a pending command alive, capture localStorage, and verify reload does not restore it.
    await sendText('/model');
    assert.equal(doc.querySelectorAll('.chat-ububble-command').length, 1);
    for (let i = 0; i < w.localStorage.length; i += 1) {
      const k = w.localStorage.key(i);
      savedStorage[k] = w.localStorage.getItem(k);
    }
  } finally {
    page.close();
  }

  nextPoll = { source: 'antigravity', paneId: '%1', cursor: 'c7', reset: false, events: [] };
  const reloaded = await makePage();
  try {
    reloaded.doc.querySelector('#srail-list .sitem[data-session-id="ct-4663"]').click();
    await settle();
    await settle();
    assert.equal(reloaded.doc.querySelectorAll('.chat-ububble-command').length, 0, 'reload must not restore a pending command');
  } finally {
    reloaded.close();
  }
});

function noTranscriptResp() {
  return {
    ...jsonResp({ error: 'transcript not found' }, 404),
    headers: { get: (k) => (String(k).toLowerCase() === 'x-chat-error-reason' ? 'no-transcript' : '') },
  };
}

async function runEmptyResetCase(cli, cmd, { emptyVia404 = false } = {}) {
  let replyIdx = 0;
  const oldEvents = [
    { id: `${cli}-u1`, kind: 'user', rev: 1, text: `earlier ${cli} question`, ts: '2026-12-30T16:00:00Z' },
    { id: `${cli}-a1`, kind: 'assistant', rev: 1, text: `earlier ${cli} answer`, ts: '2026-12-30T16:00:05Z' },
  ];
  const replies = [
    () => jsonResp({ source: cli, paneId: '%1', cursor: 'c1', reset: false, events: oldEvents }),
    () => (emptyVia404 ? noTranscriptResp() : jsonResp({ source: cli, paneId: '%1', cursor: 'c2', reset: true, events: [] })),
    () => (emptyVia404 ? noTranscriptResp() : jsonResp({ source: cli, paneId: '%1', cursor: 'c2', reset: false, events: [] })),
  ];
  const session = sessionRow({ id: `ct-d5-${cli}`, cli, label: cli, agentState: 'idle', chatSupported: true });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url) => {
      const u = String(url);
      if (u === '/api/terms') return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [session], targets: [], foremen: [] });
      if (u === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      if (u.includes('/history?')) return jsonResp({ lines: [], alternateOn: true });
      if (u.includes('/chat/send')) return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' });
      if (u.includes('/chat?')) {
        const make = replies[Math.min(replyIdx, replies.length - 1)];
        replyIdx += 1;
        return make();
      }
      return jsonResp({}, 404);
    },
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector(`#srail-list .sitem[data-session-id="ct-d5-${cli}"]`).click();
    await settle();
    await settle();
    assert.match(doc.querySelector('.chat-stream').textContent, new RegExp(`earlier ${cli} question`));

    const input = doc.querySelector('.chat-input');
    input.value = cmd;
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    await settle();

    Object.defineProperty(doc, 'hidden', { configurable: true, value: true });
    doc.dispatchEvent(new w.Event('visibilitychange'));
    Object.defineProperty(doc, 'hidden', { configurable: true, value: false });
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    await settle();

    const ns = doc.querySelector('.chat-meta.chat-new-session');
    assert.ok(ns, `${cli}: empty reset must show quiet New session line`);
    assert.match(ns.textContent, /^New session · \d{1,2}:\d{2}/, `${cli}: New session line must include time`);
    assert.equal(doc.querySelectorAll('.chat-ububble-command').length, 0, `${cli}: empty reset must drop pending reset command`);
    assert.doesNotMatch(doc.querySelector('.chat-stream').textContent, new RegExp(`earlier ${cli} question`), `${cli}: earlier messages must disappear from Chat`);

    doc.getElementById('btn-history').click();
    await settle();
    await settle();
    assert.match(doc.getElementById('history-body').textContent, new RegExp(`earlier ${cli} question`), `${cli}: earlier messages must remain in History`);
  } finally {
    page.close();
  }
}

// Bug it catches (#4663 D5, E1, E5): empty new session after /clear returning 404 no-transcript kept old Chat
// messages, kept /clear pending, hid New session, and showed "No conversation yet." in History.
test('empty reset after /clear returning 404 no-transcript for claude shows New session and keeps History', () => runEmptyResetCase('claude', '/clear', { emptyVia404: true }));
// Bug it catches (#4663 D5, E5): empty codex reset after /new showed No conversation yet and lost History.
test('empty reset after /new for codex shows New session and keeps History', () => runEmptyResetCase('codex', '/new'));
// Bug it catches (#4663 D5, E5): empty opencode reset after /clear showed No conversation yet and lost History.
test('empty reset after /clear for opencode shows New session and keeps History', () => runEmptyResetCase('opencode', '/clear'));
// Bug it catches (#4663 D5, E5): empty antigravity reset after /clear showed No conversation yet and lost History.
test('empty reset after /clear for antigravity shows New session and keeps History', () => runEmptyResetCase('antigravity', '/clear'));

// Bug it catches (E2): merging archived prior-session events by ID overwrote earlier messages when a new
// session reused event IDs (agy:0:0), and Load earlier dropped or misordered archived messages.
test('History preserves archived events across colliding IDs, repeated /clear, Load earlier, and reset', async () => {
  let mode = 'tail1';
  const session = sessionRow({ id: 'ct-e2', cli: 'antigravity', label: 'agy', agentState: 'idle', chatSupported: true });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: (url) => {
      const u = String(url);
      if (u === '/api/terms') return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [session], targets: [], foremen: [] });
      if (u === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      if (u.includes('/history?')) return jsonResp({ lines: [], alternateOn: true });
      if (u.includes('/chat/send')) return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%1' });
      if (u.includes('/chat?')) {
        if (mode === 'tail1') {
          return jsonResp({ source: 'antigravity', agentSessionId: 'sid-1', paneId: '%1', cursor: 'c1', reset: false, events: [
            { id: 'agy:0:0', kind: 'user', rev: 1, text: 'session one question', ts: '2026-12-30T16:00:00Z' },
          ] });
        }
        if (mode === 'reset2') {
          return jsonResp({ source: 'antigravity', agentSessionId: 'sid-2', paneId: '%1', cursor: 'c2', reset: true, hasMore: true, beforeCursor: 'b1', events: [
            { id: 'agy:0:0', kind: 'user', rev: 1, text: 'session two question', ts: '2026-12-30T16:05:00Z' },
          ] });
        }
        if (mode === 'reset3') {
          return jsonResp({ source: 'antigravity', agentSessionId: 'sid-3', paneId: '%1', cursor: 'c3', reset: true, hasMore: true, beforeCursor: 'b2', events: [
            { id: 'agy:0:0', kind: 'user', rev: 1, text: 'session three tail', ts: '2026-12-30T16:10:05Z' },
          ] });
        }
        if (mode === 'older') {
          return jsonResp({ source: 'antigravity', agentSessionId: 'sid-3', paneId: '%1', cursor: 'c3', reset: false, hasMore: true, beforeCursor: 'b3', events: [
            { id: 'agy:0:0-old', kind: 'user', rev: 1, text: 'session three earlier', ts: '2026-12-30T16:10:00Z' },
          ] });
        }
        if (mode === 'olderReset') {
          return jsonResp({ source: 'antigravity', agentSessionId: 'sid-3', paneId: '%1', cursor: 'c4', reset: true, hasMore: false, beforeCursor: null, events: [
            { id: 'agy:0:0', kind: 'user', rev: 1, text: 'session three after reset', ts: '2026-12-30T16:11:00Z' },
          ] });
        }
      }
      return jsonResp({}, 404);
    },
    setup: (w) => {
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    const poll = async (nextMode) => {
      mode = nextMode;
      Object.defineProperty(doc, 'hidden', { configurable: true, value: true });
      doc.dispatchEvent(new w.Event('visibilitychange'));
      Object.defineProperty(doc, 'hidden', { configurable: true, value: false });
      doc.dispatchEvent(new w.Event('visibilitychange'));
      await settle();
      await settle();
    };
    doc.querySelector('#srail-list .sitem[data-session-id="ct-e2"]').click();
    await settle();
    await settle();

    // First reset to session two (reuses agy:0:0), then second reset to session three (reuses agy:0:0).
    await poll('reset2');
    await poll('reset3');

    doc.getElementById('btn-history').click();
    await settle();
    await settle();
    let text = doc.getElementById('history-body').textContent;
    assert.ok(text.includes('session one question'), 'session one must not be overwritten by colliding agy:0:0');
    assert.ok(text.includes('session two question'), 'session two must not be overwritten by colliding agy:0:0');
    assert.ok(text.includes('session three tail'), 'current session tail must appear in History');

    // Load earlier page of current session: must appear after archived sessions and before tail.
    mode = 'older';
    doc.getElementById('btn-history-more').click();
    await settle();
    await settle();
    text = doc.getElementById('history-body').textContent;
    const i1 = text.indexOf('session one question');
    const i2 = text.indexOf('session two question');
    const i3Old = text.indexOf('session three earlier');
    const i3Tail = text.indexOf('session three tail');
    assert.ok(i1 >= 0 && i2 > i1 && i3Old > i2 && i3Tail > i3Old, `wrong History order: ${text}`);

    // Load earlier returning reset: true must keep archived prior sessions.
    mode = 'olderReset';
    doc.getElementById('btn-history-more').click();
    await settle();
    await settle();
    text = doc.getElementById('history-body').textContent;
    assert.ok(text.includes('session one question'), 'data.reset on Load earlier must keep session one');
    assert.ok(text.includes('session two question'), 'data.reset on Load earlier must keep session two');
    assert.ok(text.includes('session three after reset'), 'data.reset on Load earlier must show new tail');
  } finally {
    page.close();
  }
});

// Bug it catches (#4662 D1/D2/D3/D4/D5): contenteditable Chat boxes must never emit <br>/HTML/&nbsp;,
// must round-trip empty lines, trailing spaces, tabs, and emoji through send and Edit, strip HTML on paste
// while still attaching pasted pictures, keep draft + caret across redraws, and behave as editable fields.
test('contenteditable Chat boxes preserve exact text, strip pasted HTML, attach images, keep caret on redraw, and block disabled focus', async () => {
  const sessions = [sessionRow({ id: 'ct-ce', cli: 'claude', label: 'ce', agentState: 'working' })];
  const sent = [];
  const uploads = [];
  let timers;
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeInteractiveChatRouter({
      sessions,
      chatReplies: [{ source: 'claude', paneId: '%9', cursor: 'c1', reset: false, events: [{ id: 'a1', kind: 'assistant', text: 'working' }] }],
      onSend: (_url, body) => {
        sent.push(body);
        return jsonResp({ ok: true, submitted: true, cancelled: false, paneId: '%9' });
      },
      onUpload: (_url, opts) => {
        uploads.push(opts.headers['X-File-Name']);
        return jsonResp({ path: `/tmp/conveyor-term-uploads/ct-ce/${decodeURIComponent(opts.headers['X-File-Name'])}` });
      },
    }),
    setup: (w) => {
      timers = installFakeTimers(w);
      loadLinksHelper(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc, sockets, adapters } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-ce"]').click();
    await settle();
    await settle();
    sockets[0].open();

    // D1: no textarea anywhere in Chat.
    assert.equal(doc.querySelector('.pane-chat textarea'), null);
    const input = doc.querySelector('.chat-input');
    const cbox = doc.querySelector('.chat-cbox');
    assert.equal(input.tagName, 'DIV');
    assert.equal(input.getAttribute('contenteditable'), 'plaintext-only');
    assert.equal(input.getAttribute('role'), 'textbox');
    assert.equal(input.getAttribute('aria-multiline'), 'true');
    assert.equal(input.getAttribute('aria-label'), 'Chat message');

    // Empty hint stays active when a browser leaves <br> or <div><br></div> inside the box,
    // and clicking .chat-cbox places the caret before the sentinel (offset 0), never after it.
    input.innerHTML = '<br>';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(input.value, '');
    assert.equal(input.dataset.empty, '1');
    input.blur();
    cbox.click();
    assert.equal(w.getSelection().anchorNode, input);
    assert.equal(w.getSelection().anchorOffset, 0);
    input.innerHTML = '<div><br></div>';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(input.value, '');
    assert.equal(input.dataset.empty, '1');
    input.blur();
    cbox.click();
    assert.equal(w.getSelection().anchorNode, input.firstChild);
    assert.equal(w.getSelection().anchorOffset, 0);

    // Browser DOM shapes (<br>, <div>, &nbsp;) normalize to plain text with no HTML or hard space.
    input.innerHTML = 'first&nbsp;line<div><br></div><div><br></div><div>🙂\tend   </div>';
    assert.equal(input.value, 'first line\n\n\n🙂\tend   ');

    // D2: exact text with two empty lines, tab, emoji, and trailing spaces at the very end round-trips through Edit and send.
    const exact = 'first\n\n\n🙂\tend   ';
    assert.notEqual(exact.trimEnd(), exact);
    input.value = exact;
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    assert.equal(input.dataset.empty, '0');
    assert.equal(input.value, exact);

    // Queue while working, open Edit, confirm exact value, save, and send.
    doc.querySelector('.chat-submit-btn').click();
    await settle();
    doc.querySelector('.chat-queue-edit').click();
    const editInput = doc.querySelector('.chat-queue-input');
    assert.equal(doc.querySelector('.pane-chat textarea'), null);
    assert.equal(editInput.value, exact);

    // Pasted HTML into queue edit box yields plain text (no tags).
    editInput.setSelectionRange(editInput.value.length, editInput.value.length);
    const editHtmlPaste = new w.Event('paste', { bubbles: true, cancelable: true });
    editHtmlPaste.clipboardData = {
      files: [],
      items: [],
      getData: (t) => (t === 'text/html' ? '<b>!</b>' : (t === 'text/plain' ? '!' : '')),
    };
    editInput.dispatchEvent(editHtmlPaste);
    assert.equal(editHtmlPaste.defaultPrevented, true, 'HTML paste must be intercepted');
    assert.equal(editInput.value, `${exact}!`);
    // Undo the appended '!' back to exact text before saving.
    editInput.setRangeText('', exact.length, exact.length + 1, 'end');
    doc.querySelector('.chat-queue-save').click();
    doc.querySelector('.chat-queue-send').click();
    await settle();
    await settle();
    assert.equal(sent.length, 1);
    assert.equal(sent[0].text, exact);

    // D3: pasted HTML with no text/plain falls back to plain text, skipping non-rendered tags.
    input.value = '';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    const htmlOnlyPaste = new w.Event('paste', { bubbles: true, cancelable: true });
    htmlOnlyPaste.clipboardData = {
      files: [],
      items: [],
      getData: (t) => (t === 'text/html' ? '<div><style>p{color:red}</style><script>alert(1)</script><noscript>nojs</noscript><template>tpl</template><b>hello</b> <i>world</i></div>' : ''),
    };
    input.dispatchEvent(htmlOnlyPaste);
    assert.equal(htmlOnlyPaste.defaultPrevented, true);
    assert.equal(input.value, 'hello world');
    assert.equal(input.innerHTML.includes('<b'), false);

    // setRangeText supports start, select, end, and preserve modes.
    input.setSelectionRange(0, 5);
    input.setRangeText('hi', 0, 5, 'select');
    assert.equal(input.value, 'hi world');
    assert.deepEqual([input.selectionStart, input.selectionEnd], [0, 2]);
    input.setRangeText('!', undefined, undefined, 'end');
    assert.equal(input.value, '! world');
    assert.deepEqual([input.selectionStart, input.selectionEnd], [1, 1]);
    input.setRangeText('ok', 0, 1, 'start');
    assert.equal(input.value, 'ok world');
    assert.deepEqual([input.selectionStart, input.selectionEnd], [0, 0]);
    input.setSelectionRange(5, 8);
    input.setRangeText('NEW', 0, 2, 'preserve');
    assert.equal(input.value, 'NEW world');
    assert.deepEqual([input.selectionStart, input.selectionEnd], [6, 9]);
    input.dispatchEvent(new w.Event('input', { bubbles: true }));

    // Click on empty .chat-cbox focuses composer and places caret at end.
    input.blur();
    cbox.click();
    assert.equal(doc.activeElement, input);
    assert.deepEqual([input.selectionStart, input.selectionEnd], [input.value.length, input.value.length]);

    // Selection set before focus is restored on focus().
    const preFocusText = input.value;
    input.blur();
    input.setSelectionRange(1, 3);
    input.focus();
    assert.deepEqual([input.selectionStart, input.selectionEnd], [1, 3]);
    assert.equal(w.getSelection().toString(), preFocusText.slice(1, 3));

    // Native typing updates saved selection so blurring with selection moved outside preserves the caret.
    input.textContent = 'hello';
    const nativeRange = doc.createRange();
    nativeRange.setStart(input.firstChild, 5);
    nativeRange.setEnd(input.firstChild, 5);
    const liveSel = w.getSelection();
    liveSel.removeAllRanges();
    liveSel.addRange(nativeRange);
    input.dispatchEvent(new w.Event('input', { bubbles: true }));
    const outsideRange = doc.createRange();
    outsideRange.setStart(cbox, 0);
    outsideRange.setEnd(cbox, 0);
    liveSel.removeAllRanges();
    liveSel.addRange(outsideRange);
    input.blur();
    assert.deepEqual([input.selectionStart, input.selectionEnd], [5, 5]);
    input.setRangeText('!');
    assert.equal(input.value, 'hello!');
    input.value = 'NEW world';
    input.dispatchEvent(new w.Event('input', { bubbles: true }));

    // D5: redraw (poll) while typing keeps text and caret in place.
    input.focus();
    input.setSelectionRange(3, 3);
    timers.flush(1500);
    await settle();
    await settle();
    assert.equal(input.value, 'NEW world');
    assert.equal(doc.activeElement, input);
    assert.deepEqual([input.selectionStart, input.selectionEnd], [3, 3]);

    // Pasted image attaches even when text/html is also present on clipboardData.
    const imgFile = new w.File([new Uint8Array([1, 2, 3])], 'shot.png', { type: 'image/png' });
    const imgPaste = new w.Event('paste', { bubbles: true, cancelable: true });
    imgPaste.clipboardData = {
      files: [imgFile],
      items: [],
      getData: (t) => (t === 'text/html' ? '<img src="x">' : ''),
    };
    input.dispatchEvent(imgPaste);
    await settle();
    await settle();
    assert.equal(imgPaste.defaultPrevented, true);
    assert.equal(uploads.length, 1, 'pasted image must upload instead of pasting HTML');
    assert.equal(input.value, 'NEW world', 'pasted image must not alter draft text');

    // Editable-field helpers recognize contenteditable="plaintext-only" and exclude disabled contenteditable="false".
    assert.equal(w.DASH_TERM_CHAT_MODE.isUserUpKey({ key: 'ArrowUp', target: input }), false);
    assert.equal(w.DASH_TERM_CHAT_MODE.isUserDownKey({ key: 'ArrowDown', target: input }), false);
    assert.equal(w.DASH_TERM_UI.isEditableOutsidePanes({ els: { paneHost: doc.getElementById('panes') } }, input), true);

    // Disabled box (when session ends) cannot be edited or focused.
    adapters[0].emitProgramStatus({ state: 'idle' });
    doc.querySelector('#srail-list .sitem[data-session-id="ct-ce"]').click();
    input.disabled = true;
    assert.equal(input.getAttribute('contenteditable'), 'false');
    assert.equal(input.getAttribute('aria-disabled'), 'true');
    assert.equal(input.getAttribute('tabindex'), null);
    assert.notEqual(doc.activeElement, input);
    input.focus();
    assert.notEqual(doc.activeElement, input, 'disabled box must not accept focus');
    w.DASH_FOCUS.focusQuiet(input);
    assert.notEqual(doc.activeElement, input, 'disabled box must not accept focusQuiet');
    assert.equal(w.DASH_TERM_UI.isEditableOutsidePanes({ els: { paneHost: doc.getElementById('panes') } }, input), false);
    assert.equal(w.DASH_TERM_CHAT_MODE.isUserUpKey({ key: 'ArrowUp', target: input }), true);
  } finally {
    page.close();
  }
});

// Bug it catches (#4670 D1-D4): Chat showed only run duration with no date/time on user messages,
// answers, runs, steps, hooks, machine lines, pending sends, or older pages; invented times for missing ts;
// recreated completed DOM nodes on elapsed ticks; or allowed run labels to push times off a 390px screen.
test('Chat displays device-zone date and time across messages, runs, steps, hooks, pending sends, and older pages', async () => {
  const dtFmt = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
  const tFmt = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
  const fullFmt = new Intl.DateTimeFormat(undefined, {
    month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit', second: '2-digit', timeZoneName: 'short',
  });
  const fmtDt = (iso) => dtFmt.format(new Date(iso));
  const fmtT = (iso) => tFmt.format(new Date(iso));
  const fmtFull = (iso) => fullFmt.format(new Date(iso));

  const t29u = '2026-12-29T22:41:10Z';
  const t29r1 = '2026-12-29T22:41:20Z';
  const t29r2 = '2026-12-29T22:42:05Z';
  const t29a = '2026-12-29T22:42:30Z';
  const t30u = '2026-12-30T18:47:00Z';
  const t30h = '2026-12-30T18:47:30Z';
  const t30m = '2026-12-30T18:47:45Z';
  const t30p = '2026-12-30T18:48:00Z';
  const t30run = '2026-12-30T18:48:10Z';
  const t30a = '2026-12-30T18:52:00Z';
  const t30old = '2026-12-29T20:00:00Z';
  const baseNow = Date.parse('2026-12-30T18:48:15Z');

  let pollCount = 0;
  let timers;
  let nowMs = baseNow;
  const session = sessionRow({ id: 'ct-4670', cli: 'claude', agentState: 'working', chatSupported: true });
  const baseRouter = makeChatRouter({
    sessions: [session],
    chatReplies: [
      {
        source: 'claude', cursor: 'c1', reset: false, hasMore: true, beforeCursor: 'older-1',
        events: [
          { id: 'u29', kind: 'user', rev: 1, text: 'Is the release ready?', ts: t29u },
          { id: 'r1', kind: 'tool', rev: 2, tool: 'Read', stepKind: 'read', label: 'Read release notes', status: 'ok', durationSec: 2, ts: t29r1 },
          { id: 'r2', kind: 'tool', rev: 2, tool: 'Bash', stepKind: 'run', label: 'Check test run', status: 'ok', durationSec: 31, ts: t29r2 },
          { id: 'a29', kind: 'assistant', rev: 1, text: 'Not yet.', ts: t29a },
          { id: 'u-nots', kind: 'user', rev: 1, text: 'No timestamp here' },
          { id: 'u30', kind: 'user', rev: 1, text: 'Build it now', ts: t30u },
          { id: 'h30', kind: 'meta', rev: 1, metaType: 'hook', hookKind: 'conveyor', hookName: 'Stop', text: 'Conveyor: idle', detail: 'Details', ts: t30h },
          { id: 'm30', kind: 'meta', rev: 1, metaType: 'compacted', text: 'Conversation shortened', ts: t30m },
          { id: 'p30', kind: 'prompt', rev: 1, promptId: 'pr1', text: 'Pick one', ts: t30p },
          { id: 't-live', kind: 'tool', rev: 1, tool: 'Bash', stepKind: 'run', label: 'Very long running command label that must truncate before the time on 390px screens', status: 'pending', ts: t30run },
          { id: 'a30', kind: 'assistant', rev: 1, text: 'Done soon.', ts: t30a },
        ],
      },
    ],
  });
  const page = await bootTerminalPage({
    width: 390,
    fetchHandler: async (url, init) => {
      const u = String(url);
      if (u.includes('before=older-1')) {
        return jsonResp({
          source: 'claude', cursor: 'c1', reset: false, hasMore: false, beforeCursor: null,
          events: [{ id: 'u-old', kind: 'user', rev: 1, text: 'Earlier message', ts: t30old }],
        });
      }
      if (u.includes('/chat?cursor=')) {
        pollCount += 1;
        return jsonResp({ source: 'claude', cursor: 'c1', reset: false, hasMore: true, beforeCursor: 'older-1', events: [] });
      }
      return baseRouter(url, init);
    },
    setup: (w) => {
      timers = installFakeTimers(w);
      w.Date.now = () => nowMs;
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector('#srail-list .sitem[data-session-id="ct-4670"]').click();
    await settle();
    await settle();

    const stream = doc.querySelector('.chat-stream');
    // Dec 29 user + assistant + run + steps (no date inside run steps).
    const u29Time = stream.querySelector('.ct-u[data-ev-id="u29"] > time.ct-when');
    assert.ok(u29Time);
    assert.equal(u29Time.textContent, fmtDt(t29u));
    assert.equal(u29Time.dateTime, new Date(t29u).toISOString());
    assert.equal(u29Time.title, fmtFull(t29u));

    const a29El = stream.querySelector('.ct-a[data-ev-id="a29"]');
    const a29Time = a29El.querySelector(':scope > time.ct-when');
    assert.equal(a29Time.textContent, fmtDt(t29a));

    const runFold = stream.querySelector('details.chat-run-fold');
    assert.equal(runFold.querySelector('.chat-run-time time').textContent, fmtDt(t29r1));
    assert.equal(runFold.querySelector('.chat-run-time').textContent, `${fmtDt(t29r1)}\u00a0· 33s`);
    const steps = [...runFold.querySelectorAll('.chat-step')];
    assert.equal(steps[0].querySelector('.chat-step-meta').textContent, `${fmtT(t29r1)}\u00a0· 2s`);
    assert.equal(steps[1].querySelector('.chat-step-meta').textContent, `${fmtT(t29r2)}\u00a0· 31s`);

    // Missing ts shows no <time> element.
    assert.equal(stream.querySelector('.ct-u[data-ev-id="u-nots"] time'), null);

    // Hook fold, machine line, and Question fold show time at the right end.
    assert.equal(stream.querySelector('[data-ev-id="h30"] .chat-run-meta time').textContent, fmtDt(t30h));
    const m30El = stream.querySelector('.chat-meta[data-ev-id="m30"]');
    assert.ok(m30El.classList.contains('has-time'));
    assert.equal(m30El.querySelector('time.chat-meta-time').textContent, fmtDt(t30m));
    assert.equal(stream.querySelector('.chat-prompt[data-ev-id="p30"] .chat-run-meta time').textContent, fmtDt(t30p));

    // Ongoing run shows start date+time and elapsed time so far; ticking updates in place without recreating nodes.
    const liveStep = stream.querySelector('details.chat-step.is-now');
    assert.equal(liveStep.querySelector('.chat-step-time').textContent, `${fmtDt(t30run)}\u00a0· 5s`);
    nowMs = baseNow + 10000;
    timers.flush(1500);
    await settle();
    await settle();
    assert.ok(pollCount >= 1);
    assert.equal(stream.querySelector('.ct-a[data-ev-id="a29"]'), a29El, 'completed answer node must not be recreated');
    assert.equal(stream.querySelector('details.chat-step.is-now'), liveStep, 'active run node must not be recreated');
    assert.equal(liveStep.querySelector('.chat-step-time').textContent, `${fmtDt(t30run)}\u00a0· 15s`);

    // E1: Find marking elapsed text inside .chat-step-time must not duplicate duration on the next poll.
    doc.getElementById('btn-find').click();
    const findInput = doc.getElementById('find-input');
    findInput.value = '15s';
    findInput.dispatchEvent(new w.Event('input'));
    assert.ok(liveStep.querySelector('.chat-step-time mark.chat-find-hit'), 'Find highlights active elapsed time');
    nowMs = baseNow + 12000;
    timers.flush(1500);
    await settle();
    await settle();
    assert.equal(liveStep.querySelector('.chat-step-time').textContent, `${fmtDt(t30run)}\u00a0· 17s`);
    doc.getElementById('btn-find-close').click();
    assert.equal(liveStep.querySelector('.chat-step-time').textContent, `${fmtDt(t30run)}\u00a0· 17s`);

    // Pending message displays its send time.
    const pendingFrag = w.DASH_TERM_CHAT_MD.renderEventGroups(doc, [
      { id: 'u-prev', kind: 'user', text: 'before', ts: t30u },
    ], {
      sessionId: 'ct-4670',
      pending: [{ id: 'p-1', kind: 'user', pending: true, text: 'waiting', sentAtMs: Date.parse(t30a), sig: 's' }],
    });
    const pTime = pendingFrag.querySelector('[data-pending-id="p-1"] > time.ct-when');
    assert.ok(pTime);
    assert.equal(pTime.textContent, fmtDt(t30a));
    assert.equal(pTime.dateTime, new Date(t30a).toISOString());

    // Completed + active step in the same run: run line shows start date+time and elapsed so far,
    // while active step below shows time only (no date).
    const runMixed = w.DASH_TERM_CHAT_RUN.renderToolGroup(doc, [
      { id: 'rm1', kind: 'tool', rev: 2, tool: 'Read', stepKind: 'read', label: 'Read a', status: 'ok', durationSec: 2, ts: t30u },
      { id: 'rm2', kind: 'tool', rev: 1, tool: 'Bash', stepKind: 'run', label: 'Long running step', status: 'pending', ts: t30run },
    ], { nowMs: Date.parse(t30run) + 10000 });
    assert.equal(runMixed.querySelector('.chat-run-time').textContent, `${fmtDt(t30u)}\u00a0· 1m 20s`);
    assert.equal(runMixed.querySelector('details.chat-step.is-now .chat-step-time').textContent, `${fmtT(t30run)}\u00a0· 10s`);

    // Older messages loaded later show their date and time.
    Object.defineProperties(stream, {
      scrollHeight: { configurable: true, get: () => 2000 },
      clientHeight: { configurable: true, get: () => 400 },
      scrollTop: { configurable: true, get: () => 0, set: () => {} },
    });
    stream.dispatchEvent(new w.Event('scroll'));
    await settle();
    await settle();
    const uOldTime = stream.querySelector('.ct-u[data-ev-id="u-old"] > time.ct-when');
    assert.ok(uOldTime, 'older page message must show time');
    assert.equal(uOldTime.textContent, fmtDt(t30old));

    const css = fs.readFileSync(path.join(HERE, '..', '..', 'dashboard', 'terminal.css'), 'utf8');
    assert.match(css, /\.ct-when\s*\{[^}]*white-space:\s*nowrap/);
    assert.match(css, /\.chat-run-meta,\s*\.chat-step-meta\s*\{[^}]*flex:\s*none;[^}]*white-space:\s*nowrap/);
    assert.match(css, /\.chat-run-label,\s*\.chat-step-label,\s*\.chat-meta-quiet-label\s*\{[^}]*min-width:\s*0;[^}]*overflow:\s*hidden;[^}]*text-overflow:\s*ellipsis;[^}]*white-space:\s*nowrap/);
    assert.match(css, /\.chat-meta-quiet-label\s*\{[^}]*overflow-wrap:\s*anywhere/);
  } finally {
    page.close();
  }
});

// Bug it catches (#4954): loadOlder() merged older events and drew them without calling syncBackground(),
// so ended background commands whose start lived on an older page rendered as running until the next poll
// across all four CLIs (claude, codex, antigravity, opencode).
for (const cli of ['claude', 'codex', 'antigravity', 'opencode']) {
  test(`scroll back applies backgroundEnds and keeps live background work for ${cli} before the next poll`, async () => {
    const liveTask = {
      id: 'tool:live', callId: 'live', kind: 'tool', tool: 'Bash', stepKind: 'run',
      rev: 2, label: 'Keep running', status: 'running', ts: '2027-01-01T10:00:00Z',
    };
    const ended = [
      { id: 'tool:ok', callId: 'ok', kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2, label: 'Good end', status: 'running', ts: '2027-01-01T10:00:01Z' },
      { id: 'tool:err', callId: 'err', kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2, label: 'Failed end', status: 'running', ts: '2027-01-01T10:00:02Z' },
      { id: 'tool:stop', callId: 'stop', kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2, label: 'Stopped end', status: 'running', ts: '2027-01-01T10:00:03Z' },
    ];
    const backgroundEnds = { 'tool:ok': 'ok', 'tool:err': 'error', 'tool:stop': 'stopped' };
    const session = sessionRow({ id: `ct-bg-${cli}`, cli, agentState: 'idle', chatSupported: true });
    let polls = 0;
    const baseRouter = makeChatRouter({
      sessions: [session],
      chatReplies: [{
        source: cli, cursor: 'c1', reset: false, hasMore: true, beforeCursor: 'older-1',
        background: [liveTask], backgroundEnds,
        events: [{ id: 'a-tail', kind: 'assistant', rev: 1, text: 'Latest turn', ts: '2027-01-01T10:05:00Z' }],
      }],
    });
    const page = await bootTerminalPage({
      width: 669,
      fetchHandler: async (url, init) => {
        const u = String(url);
        if (u.includes('before=older-1')) {
          return jsonResp({
            source: cli, cursor: 'c1', reset: false, hasMore: false, beforeCursor: null,
            background: [liveTask], backgroundEnds,
            events: [liveTask, ...ended],
          });
        }
        if (u.includes('/chat?cursor=')) {
          polls += 1;
          return jsonResp({ source: cli, cursor: 'c1', reset: false, background: [liveTask], backgroundEnds, events: [] });
        }
        return baseRouter(url, init);
      },
      setup: (w) => {
        installFakeTimers(w);
        w.Date.now = () => Date.parse('2027-01-01T10:06:00Z');
        w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
      },
    });
    try {
      const { w, doc } = page;
      doc.querySelector(`#srail-list .sitem[data-session-id="ct-bg-${cli}"]`).click();
      await settle();
      await settle();

      const stream = doc.querySelector('.chat-stream');
      Object.defineProperties(stream, {
        scrollHeight: { configurable: true, get: () => 2000 },
        clientHeight: { configurable: true, get: () => 400 },
        scrollTop: { configurable: true, get: () => 0, set: () => {} },
      });
      stream.dispatchEvent(new w.Event('scroll'));
      await settle();
      await settle();

      assert.equal(polls, 0, 'check must run before the next poll');
      const strip = doc.querySelector('.chat-background');
      assert.equal(strip.hidden, false);
      assert.equal(strip.querySelector('button b').textContent, '1 running in background');
      strip.querySelector('button').click();
      const rows = [...strip.querySelectorAll('.chat-bg-list > *')];
      assert.equal(rows.length, 1);
      assert.equal(rows[0].querySelector('span').textContent, 'Keep running');

      const stepOf = (id) => stream.querySelector(`.chat-step[data-step-id="${id}"]`);
      assert.ok(stepOf('tool:live').classList.contains('is-background'));
      for (const id of ['tool:ok', 'tool:err', 'tool:stop']) {
        const el = stepOf(id);
        assert.ok(el, `${cli}: ${id} rendered`);
        assert.equal(el.classList.contains('is-now'), false, `${cli}: ${id} must not render active`);
        assert.equal(el.classList.contains('is-background'), false, `${cli}: ${id} must not render running in background`);
        assert.equal(el.querySelector('.chat-step-badge'), null, `${cli}: ${id} must have no background badge`);
      }
      assert.equal(stepOf('tool:ok').querySelector('.chat-err, .chat-stopped'), null);
      assert.equal(stepOf('tool:err').querySelector('.chat-err').textContent, 'failed');
      assert.equal(stepOf('tool:stop').querySelector('.chat-stopped').textContent, 'stopped');
    } finally {
      page.close();
    }
  });
}

// Bug it catches (#4954 E1): a late loadOlder() response applied its stale background snapshot after a
// live poll had already completed a task or added a resumed agent, resurrecting or dropping that step.
test('late scroll-back response does not resurrect ended tasks or drop resumed agents', async () => {
  const liveTask = {
    id: 'tool:live', callId: 'live', kind: 'tool', tool: 'Bash', stepKind: 'run',
    rev: 2, label: 'Keep running', status: 'running', ts: '2027-01-01T10:00:00Z',
  };
  const ended = [
    { id: 'tool:ok', callId: 'ok', kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2, label: 'Good end', status: 'running', ts: '2027-01-01T10:00:01Z' },
    { id: 'tool:err', callId: 'err', kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2, label: 'Failed end', status: 'running', ts: '2027-01-01T10:00:02Z' },
    { id: 'tool:stop', callId: 'stop', kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2, label: 'Stopped end', status: 'running', ts: '2027-01-01T10:00:03Z' },
  ];
  const resumedTask = {
    id: 'tool:c-msg', callId: 'c-msg', kind: 'tool', tool: 'send_message', stepKind: 'agent',
    rev: 2, label: 'Checker', status: 'running', ts: '2027-01-01T10:05:30Z',
  };
  const baseEnds = { 'tool:ok': 'ok', 'tool:err': 'error', 'tool:stop': 'stopped' };

  async function runRace({ id, pollBackground, pollEnds, expectCount, expectSteps }) {
    let timers;
    let resolveOlder;
    const olderPromise = new Promise((resolve) => { resolveOlder = resolve; });
    const session = sessionRow({ id, cli: 'claude', agentState: 'idle', chatSupported: true });
    const baseRouter = makeChatRouter({
      sessions: [session],
      chatReplies: [{
        source: 'claude', cursor: 'c1', reset: false, hasMore: true, beforeCursor: 'older-1',
        background: [liveTask], backgroundEnds: baseEnds,
        events: [{ id: 'a-tail', kind: 'assistant', rev: 1, text: 'Latest turn', ts: '2027-01-01T10:05:00Z' }],
      }],
    });
    const page = await bootTerminalPage({
      width: 669,
      fetchHandler: async (url, init) => {
        const u = String(url);
        if (u.includes('before=older-1')) return olderPromise;
        if (u.includes('/chat?cursor=')) {
          return jsonResp({ source: 'claude', cursor: 'c2', reset: false, background: pollBackground, backgroundEnds: pollEnds, events: [] });
        }
        return baseRouter(url, init);
      },
      setup: (w) => {
        timers = installFakeTimers(w);
        w.Date.now = () => Date.parse('2027-01-01T10:06:00Z');
        w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
      },
    });
    try {
      const { w, doc } = page;
      doc.querySelector(`#srail-list .sitem[data-session-id="${id}"]`).click();
      await settle();
      await settle();

      const stream = doc.querySelector('.chat-stream');
      Object.defineProperties(stream, {
        scrollHeight: { configurable: true, get: () => 2000 },
        clientHeight: { configurable: true, get: () => 400 },
        scrollTop: { configurable: true, get: () => 0, set: () => {} },
      });
      stream.dispatchEvent(new w.Event('scroll'));
      await settle();

      // Force the live poll to finish while loadOlder() is still in flight.
      const pollTimer = timers.timers.find((t) => !t.cleared && !t.ran && t.ms === 5000);
      assert.ok(pollTimer, 'idle poll timer scheduled');
      pollTimer.ran = true;
      pollTimer.fn();
      await settle();
      await settle();

      // Now deliver the stale older page carrying the pre-poll background snapshot.
      resolveOlder(jsonResp({
        source: 'claude', cursor: 'c1', reset: false, hasMore: false, beforeCursor: null,
        background: [liveTask], backgroundEnds: baseEnds,
        events: [liveTask, ...ended],
      }));
      await settle();
      await settle();

      const strip = doc.querySelector('.chat-background');
      assert.equal(strip.hidden, expectCount === 0);
      if (expectCount > 0) {
        assert.equal(strip.querySelector('button b').textContent, `${expectCount} running in background`);
      }
      expectSteps(stream);
    } finally {
      page.close();
    }
  }

  await runRace({
    id: 'ct-race-end',
    pollBackground: [],
    pollEnds: { ...baseEnds, 'tool:live': 'ok' },
    expectCount: 0,
    expectSteps: (stream) => {
      for (const id of ['tool:live', 'tool:ok', 'tool:err', 'tool:stop']) {
        const el = stream.querySelector(`.chat-step[data-step-id="${id}"]`);
        assert.ok(el, `${id} rendered`);
        assert.equal(el.classList.contains('is-background'), false, `${id} must stay ended`);
      }
      assert.equal(stream.querySelector('.chat-step[data-step-id="tool:err"] .chat-err').textContent, 'failed');
      assert.equal(stream.querySelector('.chat-step[data-step-id="tool:stop"] .chat-stopped').textContent, 'stopped');
    },
  });

  await runRace({
    id: 'ct-race-resume',
    pollBackground: [liveTask, resumedTask],
    pollEnds: baseEnds,
    expectCount: 2,
    expectSteps: (stream) => {
      assert.ok(stream.querySelector('.chat-step[data-step-id="tool:live"].is-background'));
      assert.ok(stream.querySelector('.chat-step[data-step-id="tool:c-msg"].is-background'), 'resumed agent must not be removed');
    },
  });
});

// Bug it catches (#4954 F1): when a poll starts before loadOlder() and reads an older transcript state,
// poll-first made loadOlder() discard its newer state for stale chat.bgSnapshot, and older-first let
// the stale poll overwrite the newer scroll-back state on arrival.
test('in-flight stale poll does not override newer scroll-back task state in either arrival order', async () => {
  const liveTask = {
    id: 'tool:live', callId: 'live', kind: 'tool', tool: 'Bash', stepKind: 'run',
    rev: 2, label: 'Keep running', status: 'running', ts: '2027-01-01T10:00:00Z',
  };
  const ended = [
    { id: 'tool:ok', callId: 'ok', kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2, label: 'Good end', status: 'running', ts: '2027-01-01T10:00:01Z' },
    { id: 'tool:err', callId: 'err', kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2, label: 'Failed end', status: 'running', ts: '2027-01-01T10:00:02Z' },
    { id: 'tool:stop', callId: 'stop', kind: 'tool', tool: 'Bash', stepKind: 'run', rev: 2, label: 'Stopped end', status: 'running', ts: '2027-01-01T10:00:03Z' },
  ];
  const resumedTask = {
    id: 'tool:c-msg', callId: 'c-msg', kind: 'tool', tool: 'send_message', stepKind: 'agent',
    rev: 2, label: 'Checker', status: 'running', ts: '2027-01-01T10:05:30Z',
  };
  const staleEnds = { 'tool:ok': 'ok', 'tool:err': 'error', 'tool:stop': 'stopped' };
  const newerEnds = { ...staleEnds, 'tool:live': 'ok' };

  async function runOrder(order) {
    let timers;
    let resolvePoll;
    let resolveOlder;
    let pollCount = 0;
    const stalePollPromise = new Promise((resolve) => { resolvePoll = resolve; });
    const olderPromise = new Promise((resolve) => { resolveOlder = resolve; });
    const id = `ct-f1-${order}`;
    const session = sessionRow({ id, cli: 'claude', agentState: 'idle', chatSupported: true });
    const baseRouter = makeChatRouter({
      sessions: [session],
      chatReplies: [{
        source: 'claude', cursor: 'c1', reset: false, hasMore: true, beforeCursor: 'older-1',
        background: [liveTask], backgroundEnds: staleEnds,
        events: [{ id: 'a-tail', kind: 'assistant', rev: 1, text: 'Latest turn', ts: '2027-01-01T10:05:00Z' }],
      }],
    });
    const page = await bootTerminalPage({
      width: 669,
      fetchHandler: async (url, init) => {
        const u = String(url);
        if (u.includes('before=older-1')) return olderPromise;
        if (u.includes('/chat?cursor=')) {
          pollCount += 1;
          if (pollCount === 1) return stalePollPromise;
          return jsonResp({ source: 'claude', cursor: 'c2', reset: false, background: [resumedTask], backgroundEnds: newerEnds, events: [] });
        }
        return baseRouter(url, init);
      },
      setup: (w) => {
        timers = installFakeTimers(w);
        w.Date.now = () => Date.parse('2027-01-01T10:06:00Z');
        w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
      },
    });
    try {
      const { w, doc } = page;
      doc.querySelector(`#srail-list .sitem[data-session-id="${id}"]`).click();
      await settle();
      await settle();

      // Start a poll that stays in flight with the stale snapshot.
      const pollTimer = timers.timers.find((t) => !t.cleared && !t.ran && t.ms === 5000);
      assert.ok(pollTimer, 'idle poll timer scheduled');
      pollTimer.ran = true;
      pollTimer.fn();
      await settle();

      // Start scroll-back while the stale poll is still in flight.
      const stream = doc.querySelector('.chat-stream');
      Object.defineProperties(stream, {
        scrollHeight: { configurable: true, get: () => 2000 },
        clientHeight: { configurable: true, get: () => 400 },
        scrollTop: { configurable: true, get: () => 0, set: () => {} },
      });
      stream.dispatchEvent(new w.Event('scroll'));
      await settle();

      const staleResp = jsonResp({
        source: 'claude', cursor: 'c1', reset: false,
        background: [liveTask], backgroundEnds: staleEnds, events: [],
      });
      const newerResp = jsonResp({
        source: 'claude', cursor: 'c1', reset: false, hasMore: false, beforeCursor: null,
        background: [resumedTask], backgroundEnds: newerEnds,
        events: [liveTask, ...ended, resumedTask],
      });

      if (order === 'poll-first') {
        resolvePoll(staleResp);
        await settle();
        await settle();
        resolveOlder(newerResp);
      } else {
        resolveOlder(newerResp);
        await settle();
        await settle();
        resolvePoll(staleResp);
      }
      await settle();
      await settle();

      const strip = doc.querySelector('.chat-background');
      assert.equal(strip.hidden, false, `${order}: resumed agent must remain visible`);
      assert.equal(strip.querySelector('button b').textContent, '1 running in background', `${order}: only resumed agent running`);
      const liveEl = stream.querySelector('.chat-step[data-step-id="tool:live"]');
      assert.ok(liveEl, `${order}: tool:live rendered`);
      assert.equal(liveEl.classList.contains('is-background'), false, `${order}: ended command must not render running`);
      assert.ok(stream.querySelector('.chat-step[data-step-id="tool:c-msg"].is-background'), `${order}: resumed agent must render running`);
    } finally {
      page.close();
    }
  }

  await runOrder('poll-first');
  await runOrder('older-first');
});

// Bug it catches (#4954 E1): multi-page searchOlderMessages() called loadOlder() back-to-back,
// cancelling the queued poll started after page 1 before its live reply and prompt could apply.
test('multi-page search older lets a queued poll deliver live replies and prompts between pages', async () => {
  let timers;
  let resolvePage1;
  let resolvePage2;
  let resolvePoll;
  let pollCount = 0;
  const page1Promise = new Promise((resolve) => { resolvePage1 = resolve; });
  const page2Promise = new Promise((resolve) => { resolvePage2 = resolve; });
  const pollPromise = new Promise((resolve) => { resolvePoll = resolve; });
  const id = 'ct-e1-search';
  const session = sessionRow({ id, cli: 'claude', agentState: 'idle', chatSupported: true });
  const baseRouter = makeChatRouter({
    sessions: [session],
    chatReplies: [{
      source: 'claude', cursor: 'c1', reset: false, hasMore: true, beforeCursor: 'older-1',
      events: [{ id: 'a-tail', kind: 'assistant', rev: 1, text: 'Latest turn', ts: '2027-01-01T10:05:00Z' }],
    }],
  });
  const page = await bootTerminalPage({
    width: 669,
    fetchHandler: async (url, init) => {
      const u = String(url);
      if (u.includes('before=older-1')) return page1Promise;
      if (u.includes('before=older-2')) return page2Promise;
      if (u.includes('/chat?cursor=')) {
        pollCount += 1;
        return pollPromise;
      }
      return baseRouter(url, init);
    },
    setup: (w) => {
      timers = installFakeTimers(w);
      w.Date.now = () => Date.parse('2027-01-01T10:06:00Z');
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    const { w, doc } = page;
    doc.querySelector(`#srail-list .sitem[data-session-id="${id}"]`).click();
    await settle();
    await settle();

    doc.getElementById('btn-find').click();
    const findInput = doc.getElementById('find-input');
    findInput.value = 'missing-term';
    findInput.dispatchEvent(new w.Event('input'));
    doc.getElementById('btn-find-older').click();
    await settle();

    // Fire the poll timer while page 1 is in flight so it queues behind page 1.
    const pollTimer = timers.timers.find((t) => !t.cleared && !t.ran && t.ms === 5000);
    assert.ok(pollTimer, 'idle poll timer scheduled');
    pollTimer.ran = true;
    pollTimer.fn();
    await settle();
    assert.equal(pollCount, 0, 'poll waits for page 1 instead of racing it');

    // Resolve page 1 without the search term so searchOlderMessages() immediately requests page 2.
    resolvePage1(jsonResp({
      source: 'claude', cursor: 'c1', reset: false, hasMore: true, beforeCursor: 'older-2',
      events: [{ id: 'a-old-1', kind: 'assistant', rev: 1, text: 'First older page', ts: '2027-01-01T10:04:00Z' }],
    }));
    await settle();
    await settle();
    assert.equal(pollCount, 1, 'queued poll starts after page 1');

    // Deliver a live reply and prompt on that poll while page 2 is still pending.
    resolvePoll(jsonResp({
      source: 'claude', cursor: 'c2', reset: false,
      events: [{ id: 'a-live', kind: 'assistant', rev: 1, text: 'Live reply during search', ts: '2027-01-01T10:05:30Z' }],
      prompt: {
        id: 'menu:continue', rev: 1, cli: 'claude', kind: 'question', quietMs: 3000,
        body: 'Continue?', choices: [{ id: '1', label: 'Yes' }, { id: '2', label: 'No' }],
      },
    }));
    await settle();
    await settle();

    assert.match(doc.querySelector('.chat-stream').textContent, /Live reply during search/);
    assert.match(doc.querySelector('.pane-chat').textContent, /Continue\?/);

    resolvePage2(jsonResp({
      source: 'claude', cursor: 'c2', reset: false, hasMore: false, beforeCursor: null,
      events: [{ id: 'a-old-2', kind: 'assistant', rev: 1, text: 'Second older page', ts: '2027-01-01T10:03:00Z' }],
    }));
    await settle();
    await settle();
  } finally {
    page.close();
  }
});
