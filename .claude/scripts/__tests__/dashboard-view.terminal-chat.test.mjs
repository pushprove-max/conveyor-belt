// SPDX-License-Identifier: Apache-2.0
// jsdom tests for the live Chat transcript overlay, [Chat | Terminal] toggles, Cmd/Ctrl+Shift+J,
// mobile passive attach, cursor polling, safe-DOM Markdown/diffs/diagrams, and inline images/lightbox.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { bootTerminalPage, jsonResp, installFakeTimers } from './dashboard-view.terminal-helpers.mjs';
import { settle } from './dashboard-view.helpers.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const DASH = path.join(HERE, '..', '..', 'dashboard');
const readDash = (rel) => fs.readFileSync(path.join(DASH, rel), 'utf8');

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

function makeChatRouter({ sessions, chatReplies = [] }) {
  let chatIdx = 0;
  return (url, opts) => {
    if (url === '/api/terms') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
    }
    if (url === '/api/terms/ticket' && opts?.method === 'POST') {
      return jsonResp({ ticket: 'tk-1' });
    }
    if (String(url).includes('/chat?')) {
      const reply = chatReplies[Math.min(chatIdx, chatReplies.length - 1)] || { source: 'claude', cursor: 'c1', reset: false, events: [] };
      chatIdx += 1;
      return typeof reply === 'function' ? reply(url) : jsonResp(reply);
    }
    return jsonResp({}, 404);
  };
}

function loadLinksHelper(w) {
  // Reuse the real CT_TERM link/URL helpers while keeping bootTerminalPage's fake adapter spy.
  const fakeCT = w.CT_TERM;
  for (const file of [
    'parts/ct-term-osc52.js',
    'parts/ct-term-search.js',
    'parts/ct-term-status.js',
    'parts/ct-term-links.js',
    'parts/ct-term-prefs.js',
    'parts/ct-term-webgl.js',
    'parts/ct-term.js',
  ]) {
    w.eval(readDash(file));
  }
  const realCT = w.CT_TERM;
  w.CT_TERM = Object.freeze({
    ...realCT,
    createTermAdapter: fakeCT.createTermAdapter,
  });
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
    const saved = JSON.parse(w.localStorage.getItem('conveyor-terminal-prefs-1'));
    assert.equal(saved.viewMode, 'chat', 'device viewMode persists in localStorage');
    assert.equal(saved.chatByCli.claude, 'chat');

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
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat', chatByCli: { claude: 'chat' } }));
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
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ mobileSizing: 'fit', viewMode: 'chat', chatByCli: { claude: 'chat' } }));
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
    { cursor: 'c1', reset: false, events: [{ id: 't1', kind: 'tool', rev: 1, tool: 'read_file', input: { Path: 'a.js' }, status: 'pending' }] },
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
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat', chatByCli: { claude: 'chat' } }));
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
    assert.equal(doc.querySelector('.chat-tool-status').textContent, 'ok');
    assert.equal(doc.querySelector('.chat-tool-name').textContent, 'read_file', 'rev-2 merge must keep rev-1 tool name');
    assert.equal(doc.querySelector('.chat-tool-target').textContent, 'a.js', 'rev-2 merge must keep rev-1 tool target');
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
    { id: 'tl1', kind: 'tool', rev: 1, tool: 'read_file', input: { Path: 'src/a.js' }, status: 'ok' },
    { id: 'tl2', kind: 'tool', rev: 1, tool: 'read_file', input: { Path: 'src/b.js' }, status: 'ok' },
    {
      id: 'tl3',
      kind: 'tool',
      rev: 1,
      tool: 'edit_file',
      input: { Path: 'src/a.js', Target: 'oldLine()', Replacement: 'newLine()\nextraLine()' },
      status: 'ok',
    },
    // Bug E5: Codex apply_patch (raw string) and Claude MultiEdit (lowercase edits) must produce diffs and counts.
    {
      id: 'tl3b',
      kind: 'tool',
      rev: 1,
      tool: 'apply_patch',
      input: '*** Begin Patch\n*** Update File: src/p.js\n@@\n-before\n+after1\n+after2\n*** End Patch',
      status: 'ok',
    },
    {
      id: 'tl3c',
      kind: 'tool',
      rev: 1,
      tool: 'MultiEdit',
      input: { file_path: 'src/m.js', edits: [{ old_string: 'x', new_string: 'y' }, { old_string: 'p\nq', new_string: 'r' }] },
      status: 'ok',
    },
    { id: 'tl4', kind: 'tool', rev: 1, tool: 'run_command', input: { CommandLine: 'npm test' }, output: 'ok', status: 'ok' },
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
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat', chatByCli: { claude: 'chat' } }));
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

    // Isolated Mermaid and termaid blocks.
    assert.equal(stream.querySelector('.chat-diagram[data-diagram="mermaid"]').dataset.isolated, 'true');
    assert.equal(stream.querySelector('.chat-diagram[data-diagram="termaid"]').dataset.isolated, 'true');

    // Thinking fold and grouped consecutive tool runs with diff counts (edit_file + apply_patch + MultiEdit).
    assert.match(stream.querySelector('details.chat-thinking summary').textContent, /Thought for 5s/);
    const toolFold = stream.querySelector('details.chat-tools');
    assert.match(toolFold.querySelector('summary').textContent, /Read 2 files · Edited 3 files · Ran 1 command/);
    assert.match(toolFold.querySelector('.chat-diff-add').textContent, /\+6/);
    assert.match(toolFold.querySelector('.chat-diff-del').textContent, /-5/);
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
