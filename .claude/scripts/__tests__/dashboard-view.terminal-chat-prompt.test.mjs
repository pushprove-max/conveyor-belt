// SPDX-License-Identifier: Apache-2.0
// jsdom tests for docked Chat permission, question, Foreman picker, and ambiguous TUI fallback cards,
// control/bidi sanitization, desktop 1-9 shortcuts, semantic reply POSTs, 409 handling, and Answer in Terminal.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { bootTerminalPage, jsonResp } from './dashboard-view.terminal-helpers.mjs';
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
    agentState: 'waiting',
    paneCount: 1,
    agentPaneIndex: 1,
    ...overrides,
  };
}

function loadStatusAndLinks(w) {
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

function makeRouter({ sessions, getPrompt, onReply }) {
  const replies = [];
  const router = (url, opts) => {
    if (url === '/api/terms') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
    }
    if (url === '/api/terms/ticket' && opts?.method === 'POST') {
      return jsonResp({ ticket: 'tk-1' });
    }
    if (String(url).includes('/chat?')) {
      const prompt = typeof getPrompt === 'function' ? getPrompt(url) : null;
      return jsonResp({ source: 'claude', sessionId: sessions[0].id, paneId: '%1', cursor: 'c1', reset: false, events: [], prompt });
    }
    if (String(url).endsWith('/chat/reply') && opts?.method === 'POST') {
      const body = JSON.parse(opts.body);
      replies.push(body);
      return onReply ? onReply(body, replies.length) : jsonResp({ ok: true, consumed: true, keys: ['1'] });
    }
    return jsonResp({}, 404);
  };
  return { router, replies };
}

async function openChat(page, sessionId) {
  page.w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
  page.doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`).click();
  await settle();
  await settle();
}

// Bug (#4515 slice 2): docked permission cards must sanitize control/bidi/HTML strings via textContent,
// sit above the composer, send semantic POST bodies, and reject double-taps/handle 409 cleanly.
test('desktop permission card sanitizes text, posts semantic reply, and handles 409', async () => {
  let prompt = {
    id: 'claude:perm-1',
    rev: 2,
    kind: 'permission',
    cli: 'claude',
    title: 'Bash\u202e\x07',
    command: '<b>git push</b>\x1b[31m origin main\x1b[0m\u200b',
    body: '',
    choices: [
      { id: 'allow_once', label: 'Allow once', description: '' },
      { id: 'allow_session', label: 'Allow session', description: '' },
      { id: 'deny', label: 'Deny', description: '' },
    ],
    multiSelect: false,
    allowOther: false,
  };
  let replyStatus = 409;
  const { router, replies } = makeRouter({
    sessions: [sessionRow()],
    getPrompt: () => prompt,
    onReply: (body) => {
      if (replyStatus === 409) {
        replyStatus = 200;
        return new Response('prompt changed or is no longer active', { status: 409 });
      }
      prompt = null;
      return jsonResp({ ok: true, consumed: true, keys: ['1'], promptId: body.promptId });
    },
  });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: router,
    setup: (w) => {
      loadStatusAndLinks(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    await openChat(page, 'ct-001');
    const wrap = page.doc.querySelector('.pane[data-session-id="ct-001"] .pane-chat');
    const dock = wrap.querySelector('.chat-prompt-dock');
    const comp = wrap.querySelector('.chat-comp');
    assert.equal(dock.hidden, false);
    assert.ok(dock.compareDocumentPosition(comp) & page.w.Node.DOCUMENT_POSITION_FOLLOWING, 'card must dock above composer');
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '⚠ Permission requested · Bash');
    const cmd = dock.querySelector('.chat-prompt-cmd');
    assert.equal(cmd.textContent, '<b>git push</b> origin main');
    assert.equal(cmd.querySelector('b'), null, 'must render literal HTML via textContent');

    const allowBtn = [...dock.querySelectorAll('button')].find((b) => b.textContent === 'Allow once');
    assert.ok(allowBtn);
    allowBtn.click();
    await settle();
    await settle();
    assert.equal(replies.length, 1);
    assert.deepEqual(replies[0], { promptId: 'claude:perm-1', rev: 2, action: 'allow_once', paneId: '%1' });
    assert.equal(dock.querySelector('.chat-prompt-err').hidden, false);

    // Retry succeeds and clears the card.
    allowBtn.click();
    await settle();
    await settle();
    assert.equal(replies.length, 2);
    assert.equal(dock.hidden, true);
  } finally {
    page.close();
  }
});

// Bug (#4515 slice 2): desktop keys 1-9 must select options only when the composer is empty and focus is not
// inside the custom Other input; multi-select and Other must submit semantic payloads cleanly.
test('question and Foreman picker cards support 1-9 empty-composer keys, multi-select, and Other', async () => {
  let prompt = {
    id: 'pick:d1',
    rev: 5,
    kind: 'pick',
    cli: 'foreman',
    title: 'Select an option',
    command: '',
    body: 'Choose defaults',
    choices: [
      { id: '1', label: 'Alpha', description: 'First' },
      { id: '2', label: 'Beta', description: 'Second' },
    ],
    multiSelect: true,
    allowOther: true,
  };
  const { router, replies } = makeRouter({
    sessions: [sessionRow({ id: 'ct-fm', kind: 'foreman', cli: 'codex' })],
    getPrompt: () => prompt,
    onReply: () => {
      prompt = null;
      return jsonResp({ ok: true, consumed: true });
    },
  });
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: router,
    setup: (w) => {
      loadStatusAndLinks(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    await openChat(page, 'ct-fm');
    const doc = page.doc;
    const dock = doc.querySelector('.chat-prompt-dock');
    const input = doc.querySelector('.chat-input');
    const other = dock.querySelector('.chat-prompt-other');
    const opts = [...dock.querySelectorAll('.chat-prompt-opt')];
    assert.equal(opts.length, 2);
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '? Question from Foreman Picker');

    // Non-empty composer must NOT hijack digit keys.
    input.value = 'draft';
    input.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    input.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: '1', bubbles: true, cancelable: true }));
    assert.equal(opts[0].classList.contains('sel'), false);

    // Focus inside Other input must NOT hijack digit keys even when composer is empty.
    input.value = '';
    input.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    other.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: '1', bubbles: true, cancelable: true }));
    assert.equal(opts[0].classList.contains('sel'), false);

    // Empty composer allows 1 and 2 to toggle multi-select options.
    input.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: '1', bubbles: true, cancelable: true }));
    input.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: '2', bubbles: true, cancelable: true }));
    assert.equal(opts[0].classList.contains('sel'), true);
    assert.equal(opts[1].classList.contains('sel'), true);
    assert.equal(opts[0].getAttribute('aria-checked'), 'true');

    other.value = 'custom note';
    other.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    dock.querySelector('.chat-prompt-submit').click();
    await settle();
    await settle();
    assert.deepEqual(replies[0], {
      promptId: 'pick:d1',
      rev: 5,
      action: 'submit',
      choices: ['1', '2'],
      text: 'custom note',
      paneId: '%1',
    });
  } finally {
    page.close();
  }
});

// Bug (#4515 slice 2): 390px mobile permission card uses compact labels, ambiguous prompts show the
// Waiting for input in TUI notice, and Answer in Terminal flips the same pane to live terminal and focuses it.
test('mobile 390px permission card, ambiguous TUI fallback, and one-tap Answer in Terminal', async () => {
  let prompt = {
    id: 'claude:perm-m',
    rev: 1,
    kind: 'permission',
    cli: 'claude',
    title: 'Bash',
    command: 'ls',
    body: '',
    choices: [
      { id: 'allow_once', label: 'Allow once', description: '' },
      { id: 'allow_session', label: 'Allow session', description: '' },
      { id: 'deny', label: 'Deny', description: '' },
    ],
    multiSelect: false,
    allowOther: false,
  };
  const { router } = makeRouter({
    sessions: [sessionRow({ id: 'ct-m' })],
    getPrompt: () => prompt,
  });
  const page = await bootTerminalPage({
    width: 390,
    height: 844,
    fetchHandler: router,
    setup: (w) => {
      loadStatusAndLinks(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  try {
    await openChat(page, 'ct-m');
    const dock = page.doc.querySelector('.chat-prompt-dock');
    const labels = [...dock.querySelectorAll('button')].map((b) => b.textContent);
    assert.deepEqual(labels, ['Allow once', 'Session', 'Deny', 'Answer in Terminal →']);
    assert.equal(dock.querySelector('.chat-prompt-term-btn').classList.contains('is-full'), true);

    // Switch prompt to ambiguous TUI notice and click Answer in Terminal.
    prompt = {
      id: 'claude-perm-9',
      rev: 9,
      kind: 'permission',
      cli: 'claude',
      title: 'Permission requested',
      command: '',
      body: 'Custom interactive menu',
      choices: [],
      multiSelect: false,
      allowOther: false,
    };
    const pane = page.doc.querySelector('.pane[data-session-id="ct-m"]');
    // Trigger mode cycle so the poll picks up the ambiguous prompt immediately.
    page.doc.querySelector('#mobile-view-toggle button[data-view-mode="terminal"]').click();
    await settle();
    page.doc.querySelector('#mobile-view-toggle button[data-view-mode="chat"]').click();
    await settle();
    await settle();
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, 'Waiting for input in TUI');
    assert.deepEqual([...dock.querySelectorAll('button')].map((b) => b.textContent), ['Answer in Terminal →']);

    const focusBefore = page.adapters[0].focusCalls;
    dock.querySelector('.chat-prompt-term-btn').click();
    await settle();
    assert.equal(pane.classList.contains('is-chat-open'), false, 'must switch same pane to live terminal');
    assert.ok(page.adapters[0].focusCalls > focusBefore, 'must focus the live terminal in one tap');
  } finally {
    page.close();
  }
});

// Bug (#4515 slice 2, E1): a late reply resolving 200 or rejecting 409 after a concurrent poll replaces the
// prompt must not hide the newer prompt, stamp the old error onto it, or fire an extra refresh poll.
test('late prompt reply after replacement prompt leaves newer prompt visible and error-free', async () => {
  const perm = (id, rev, title) => ({
    id,
    rev,
    kind: 'permission',
    cli: 'claude',
    title,
    command: 'ls',
    body: '',
    choices: [
      { id: 'allow_once', label: 'Allow once', description: '' },
      { id: 'deny', label: 'Deny', description: '' },
    ],
    multiSelect: false,
    allowOther: false,
  });
  let prompt = perm('claude:p1', 1, 'First');
  let chatFetches = 0;
  const deferreds = [];
  const router = (url, opts) => {
    if (url === '/api/terms') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow({ id: 'ct-r' })], targets: [], foremen: [] });
    }
    if (url === '/api/terms/ticket' && opts?.method === 'POST') {
      return jsonResp({ ticket: 'tk-1' });
    }
    if (String(url).includes('/chat?')) {
      chatFetches += 1;
      return jsonResp({ source: 'claude', sessionId: 'ct-r', paneId: '%1', cursor: `c${chatFetches}`, reset: false, events: [], prompt });
    }
    if (String(url).endsWith('/chat/reply') && opts?.method === 'POST') {
      return new Promise((resolve, reject) => { deferreds.push({ resolve, reject }); });
    }
    return jsonResp({}, 404);
  };
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: router,
    setup: (w) => {
      loadStatusAndLinks(w);
      w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
    },
  });
  const cycleChat = async () => {
    page.doc.querySelector('#view-toggle button[data-view-mode="terminal"]').click();
    await settle();
    page.doc.querySelector('#view-toggle button[data-view-mode="chat"]').click();
    await settle();
    await settle();
  };
  try {
    await openChat(page, 'ct-r');
    const dock = page.doc.querySelector('.chat-prompt-dock');
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '⚠ Permission requested · First');

    // Submit reply for p1:1, replace with p2:2 via concurrent poll, then resolve stale p1:1 with 200.
    [...dock.querySelectorAll('button')].find((b) => b.textContent === 'Allow once').click();
    await settle();
    assert.equal(deferreds.length, 1);
    prompt = perm('claude:p2', 2, 'Second');
    await cycleChat();
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '⚠ Permission requested · Second');
    const fetchesBeforeLateOk = chatFetches;
    deferreds[0].resolve(jsonResp({ ok: true, consumed: true }));
    await settle();
    await settle();
    assert.equal(dock.hidden, false, 'late 200 reply for p1:1 must not hide live p2:2');
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '⚠ Permission requested · Second');
    assert.equal(dock.querySelector('.chat-prompt-err').hidden, true);
    assert.equal(chatFetches, fetchesBeforeLateOk, 'late 200 reply must not trigger an extra poll');

    // Submit reply for p2:2, replace with p3:3 via concurrent poll, then reject stale p2:2 with 409.
    [...dock.querySelectorAll('button')].find((b) => b.textContent === 'Allow once').click();
    await settle();
    assert.equal(deferreds.length, 2);
    prompt = perm('claude:p3', 3, 'Third');
    await cycleChat();
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '⚠ Permission requested · Third');
    const fetchesBeforeLate409 = chatFetches;
    deferreds[1].resolve(new Response('prompt changed or is no longer active', { status: 409 }));
    await settle();
    await settle();
    assert.equal(dock.hidden, false);
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '⚠ Permission requested · Third');
    assert.equal(dock.querySelector('.chat-prompt-err').hidden, true, 'late 409 reply for p2:2 must not stamp error onto p3:3');
    assert.equal(chatFetches, fetchesBeforeLate409, 'late 409 reply must not trigger an extra poll');

    // Subsequent poll returning the same p3:3 keeps the error hidden.
    await cycleChat();
    assert.equal(dock.querySelector('.chat-prompt-err').hidden, true);
  } finally {
    page.close();
  }
});

// Bug (#4515 slice 2, E1): replies settling after lock, unload, tab replacement, or a prompt clear/re-appear
// cycle for the same id:rev must not mutate prompt state, stamp errors, or call onAfterReply.
test('prompt reply ignores stale responses after lock, unload, tab replacement, and replySeq change', async () => {
  const page = await bootTerminalPage({
    width: 1280,
    fetchHandler: makeRouter({ sessions: [sessionRow()], getPrompt: () => null }).router,
    setup: loadStatusAndLinks,
  });
  try {
    const api = page.w.DASH_TERM_CHAT_PROMPT;
    const perm = {
      id: 'claude:p1',
      rev: 1,
      kind: 'permission',
      cli: 'claude',
      title: 'Bash',
      command: 'echo hi',
      body: '',
      choices: [
        { id: 'allow_once', label: 'Allow once', description: '' },
        { id: 'deny', label: 'Deny', description: '' },
      ],
      multiSelect: false,
      allowOther: false,
    };
    const cases = [
      { name: 'lock', mutate: (ctx) => { ctx.state.unlocked = false; }, outcome: 'reject' },
      { name: 'unload', mutate: (ctx) => { ctx.state.unloading = true; }, outcome: 'resolve' },
      { name: 'tab-replace', mutate: (ctx) => { ctx.state.tabs.set('ct-g', { id: 'ct-g', disposed: false }); }, outcome: 'reject' },
      { name: 'reappear-same-key', mutate: (ctx) => { ctx.dock.applyPrompt(ctx.entry, null); ctx.dock.applyPrompt(ctx.entry, perm); }, outcome: 'resolve' },
    ];
    for (const c of cases) {
      let settlePost;
      let afterReplies = 0;
      const state = { unlocked: true, unloading: false, phoneLayout: false, tabs: new Map() };
      const wrap = page.doc.createElement('div');
      const dock = api.createTermChatPrompt({
        state,
        actions: { postJson: () => new Promise((resolve, reject) => { settlePost = { resolve, reject }; }) },
        sessionOf: () => sessionRow({ id: 'ct-g' }),
        isChatOpen: () => true,
        onSwitchToTerminal: () => {},
        onAfterReply: () => { afterReplies += 1; },
      });
      const entry = { id: 'ct-g', disposed: false, chat: { wrap, composer: null, promptState: dock.createPromptState() } };
      state.tabs.set('ct-g', entry);
      dock.applyPrompt(entry, perm);
      wrap.querySelector('.btn-ok').click();
      assert.equal(entry.chat.promptState.submitting, true, `${c.name}: reply must enter submitting state`);
      c.mutate({ state, dock, entry });
      if (c.outcome === 'reject') settlePost.reject(Object.assign(new Error('stale'), { status: 409 }));
      else settlePost.resolve({ ok: true });
      await settle();
      await settle();
      assert.equal(entry.chat.promptState.key, 'claude:p1:1', `${c.name}: stale reply must not clear active prompt`);
      assert.equal(entry.chat.promptState.error, '', `${c.name}: stale reply must not stamp error`);
      assert.equal(afterReplies, 0, `${c.name}: stale reply must not call onAfterReply`);
    }
  } finally {
    page.close();
  }
});

// Bug it catches: ?view=chat / ?view=terminal deep links were ignored, so a fresh browser or shots run could not open
// a chat-supported session directly in Chat mode without mutating saved preferences.
test('resolveInitialMode honors ?view=chat and ?view=terminal without changing saved prefs', async () => {
  const { router } = makeRouter({ sessions: [sessionRow({ id: 'ct-v' })], getPrompt: () => null });
  const page = await bootTerminalPage({ width: 1280, fetchHandler: router, setup: loadStatusAndLinks });
  try {
    const resolve = page.w.DASH_TERM_CHAT.resolveInitialMode;
    const s = sessionRow({ id: 'ct-v' });
    assert.equal(resolve(s, { viewMode: 'terminal', chatByCli: {} }, '?session=ct-v&view=chat'), 'chat');
    assert.equal(resolve(s, { viewMode: 'chat', chatByCli: { claude: 'chat' } }, '?session=ct-v&view=terminal'), 'terminal');
    assert.equal(resolve(s, { viewMode: 'terminal', chatByCli: {} }, '?session=ct-v&view=other'), 'terminal');
    assert.equal(resolve(sessionRow({ id: 'ct-v', chatSupported: false }), { viewMode: 'chat', chatByCli: {} }, '?view=chat'), 'terminal');
    assert.equal(page.w.localStorage.getItem('conveyor-terminal-prefs-1'), null);
  } finally {
    page.close();
  }
});
