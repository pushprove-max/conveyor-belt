// SPDX-License-Identifier: Apache-2.0
// jsdom tests for docked Chat permission, question, Foreman picker, and ambiguous TUI fallback cards,
// control/bidi sanitization, desktop 1-9 shortcuts, semantic reply POSTs, 409 handling, and Answer in Terminal.
import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { bootTerminalPage, cycleChat, jsonResp } from './dashboard-view.terminal-helpers.mjs';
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
    'parts/ct-term-queue.js',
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
    assert.equal(opts[0].querySelector('.chat-prompt-opt-hit').getAttribute('aria-checked'), 'true');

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
      if (!prompt) return new Response('transcript not found', { status: 404 });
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
  try {
    await openChat(page, 'ct-r');
    const dock = page.doc.querySelector('.chat-prompt-dock');
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '⚠ Permission requested · First');

    // Submit reply for p1:1, replace with p2:2 via concurrent poll, then resolve stale p1:1 with 200.
    [...dock.querySelectorAll('button')].find((b) => b.textContent === 'Allow once').click();
    await settle();
    assert.equal(deferreds.length, 1);
    prompt = perm('claude:p2', 2, 'Second');
    await cycleChat(page);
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
    await cycleChat(page);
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
    await cycleChat(page);
    assert.equal(dock.querySelector('.chat-prompt-err').hidden, true);

    // A failed arrow move silences menu detection, then changes the revision of the same question.
    const menu = { id: 'menu:folder', rev: 4, cli: 'claude', kind: 'question', quietMs: 3000,
      body: 'Open folder?', choices: [{ id: '1', label: 'Exit' }, { id: '2', label: 'Open' }] };
    prompt = menu;
    await cycleChat(page);
    dock.querySelectorAll('.chat-prompt-opt-hit')[1].click();
    dock.querySelector('.chat-prompt-submit').click();
    await settle();
    deferreds.at(-1).resolve(new Response('Mark did not move', { status: 409 }));
    await settle();
    for (const next of [null, { ...menu, rev: 5 }]) {
      prompt = next;
      await cycleChat(page);
      assert.equal(dock.hidden, false);
      assert.match(dock.querySelector('.chat-prompt-err').textContent, /Mark did not move/);
      assert.match(dock.textContent, /Answer in Terminal/);
    }
    const afterQuiet = page.w.performance.now() + menu.quietMs;
    page.w.performance.now = () => afterQuiet;
    prompt = null;
    await cycleChat(page);
    assert.equal(dock.hidden, true, 'a later poll must clear the failed card after an answer in Terminal');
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
    assert.equal(resolve(s, { viewMode: 'terminal' }, '?session=ct-v&view=chat'), 'chat');
    assert.equal(resolve(s, { viewMode: 'chat' }, '?session=ct-v&view=terminal'), 'terminal');
    assert.equal(resolve(s, { viewMode: 'terminal' }, '?session=ct-v&view=other'), 'terminal');
    assert.equal(resolve(s, { viewMode: 'terminal', chatByCli: { claude: 'chat' } }, '?session=ct-v'), 'terminal');
    assert.equal(resolve(sessionRow({ id: 'ct-v', chatSupported: false }), { viewMode: 'chat' }, '?view=chat'), 'terminal');
    assert.equal(page.w.localStorage.getItem('conveyor-terminal-prefs-1'), null);
  } finally {
    page.close();
  }
});

// Bug (#4547): AskUserQuestion cards must show both options with no Allow once button, render Markdown/line breaks/safe
// links without raw HTML in both the Question fold and card, show the chosen answer in the fold, and keep clicking a
// link inside an option description from selecting the option or sending an answer.
test('question card and fold render safe links on their own line, escape HTML, show answer, and ignore link clicks', async () => {
  const questionText = 'Read this:\nhttps://example.com/a\n<img onerror="alert(1)" src=x>';
  const prompt = {
    id: 'claude:ask-1',
    rev: 1,
    kind: 'question',
    cli: 'claude',
    title: 'Docs',
    command: '',
    body: questionText,
    choices: [
      { id: '1', label: 'Alpha', description: 'Details:\nhttps://example.com/opt\n```\necho hi\n```' },
      { id: '2', label: 'Beta', description: 'Plain option' },
    ],
    multiSelect: false,
    allowOther: true,
  };
  const events = [
    { id: 'prompt:ask-1', kind: 'prompt', rev: 1, role: 'assistant', promptId: 'ask-1', tool: 'AskUserQuestion', text: questionText },
    { id: 'tool:ask-1', kind: 'tool', rev: 2, role: 'assistant', callId: 'ask-1', tool: '', status: 'ok', output: 'User has answered your questions: Alpha' },
    { id: 'prompt:ask-2', kind: 'prompt', rev: 1, role: 'assistant', promptId: 'ask-2', tool: 'AskUserQuestion', text: 'Pending?' },
    { id: 'tool:ask-2', kind: 'tool', rev: 1, role: 'assistant', callId: 'ask-2', tool: 'AskUserQuestion', status: 'pending', output: null, text: 'AskUserQuestion' },
  ];
  const replies = [];
  const router = (url, opts) => {
    if (url === '/api/terms') {
      return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow({ id: 'ct-q' })], targets: [], foremen: [] });
    }
    if (url === '/api/terms/ticket' && opts?.method === 'POST') {
      return jsonResp({ ticket: 'tk-1' });
    }
    if (String(url).includes('/chat?')) {
      return jsonResp({ source: 'claude', sessionId: 'ct-q', paneId: '%1', cursor: 'c1', reset: false, events, prompt });
    }
    if (String(url).endsWith('/chat/reply') && opts?.method === 'POST') {
      replies.push(JSON.parse(opts.body));
      return jsonResp({ ok: true, consumed: true });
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
  try {
    await openChat(page, 'ct-q');
    const doc = page.doc;

    // Fold checks: heading is Question, link is on its own line, HTML is literal text, answer shows below question.
    const folds = [...doc.querySelectorAll('.chat-fold.chat-prompt')];
    assert.equal(folds.length, 2);
    const fold = folds[0];
    assert.equal(fold.querySelector('.chat-fold-sum').textContent, 'Question');
    const foldLink = fold.querySelector('a.chat-link');
    assert.ok(foldLink, 'fold must render safe link');
    assert.equal(foldLink.getAttribute('href'), 'https://example.com/a');
    assert.equal(foldLink.getAttribute('target'), '_blank');
    assert.equal(foldLink.getAttribute('rel'), 'noopener noreferrer');
    assert.equal(fold.querySelector('.chat-p').textContent, questionText);
    assert.equal(fold.querySelector('img'), null, 'fold must not parse raw HTML');
    assert.equal(fold.querySelector('.chat-prompt-answer').textContent, 'User has answered your questions: Alpha');
    // Pending tool event must not show as an answer.
    assert.equal(folds[1].querySelector('.chat-prompt-answer'), null);

    // Card checks: both answers shown, no Allow once button, link on its own line, raw HTML rendered as text.
    const dock = doc.querySelector('.chat-prompt-dock');
    const labels = [...dock.querySelectorAll('button')].map((b) => b.textContent);
    assert.equal(labels.some((t) => t.includes('Allow once')), false, 'question card must not show Allow once');
    const opts = [...dock.querySelectorAll('.chat-prompt-opt')];
    assert.equal(opts.length, 2);
    assert.ok(opts[0].textContent.includes('Alpha'));
    assert.ok(opts[1].textContent.includes('Beta'));
    const cardBody = dock.querySelector('.chat-prompt-body');
    const cardLink = cardBody.querySelector('a.chat-link');
    assert.ok(cardLink, 'card must render safe link');
    assert.equal(cardLink.getAttribute('href'), 'https://example.com/a');
    assert.equal(cardLink.getAttribute('target'), '_blank');
    assert.equal(cardLink.getAttribute('rel'), 'noopener noreferrer');
    assert.equal(cardBody.querySelector('.chat-p').textContent, questionText);
    assert.equal(cardBody.querySelector('img'), null, 'card must not parse raw HTML');

    // Option description links and Copy code buttons must not sit inside a <button>, and clicking them must not select
    // the option or send an answer.
    const descLink = opts[0].querySelector('.chat-prompt-opt-desc a.chat-link');
    assert.ok(descLink, 'option description must render safe link');
    assert.equal(descLink.getAttribute('href'), 'https://example.com/opt');
    assert.equal(descLink.closest('button'), null, 'option description link must not be nested inside a button');
    descLink.click();
    await settle();
    assert.equal(opts[0].classList.contains('sel'), false, 'clicking link in description must not select option');
    assert.equal(dock.querySelector('.chat-prompt-submit').disabled, true, 'submit must remain disabled');
    assert.equal(replies.length, 0, 'clicking link must not send an answer');

    const copyBtn = opts[0].querySelector('.chat-prompt-opt-desc .chat-copy-btn');
    assert.ok(copyBtn, 'option description code block must render Copy code button');
    assert.equal(copyBtn.parentElement.closest('button'), null, 'Copy code button must not be nested inside a button');
    copyBtn.click();
    await settle();
    assert.equal(opts[0].classList.contains('sel'), false, 'clicking Copy code in description must not select option');
    assert.equal(dock.querySelector('.chat-prompt-submit').disabled, true, 'submit must remain disabled');
    assert.equal(replies.length, 0, 'clicking Copy code must not send an answer');

    // Clicking the option text outside interactive controls still selects it without double-toggling.
    opts[0].querySelector('.chat-prompt-opt-label').click();
    await settle();
    assert.equal(opts[0].classList.contains('sel'), true);
    assert.equal(opts[0].querySelector('.chat-prompt-opt-hit').getAttribute('aria-pressed'), 'true');
    assert.equal(dock.querySelector('.chat-prompt-submit').disabled, false);

    // Clicking plain description text selects that option.
    opts[1].querySelector('.chat-prompt-opt-desc .chat-p').click();
    await settle();
    assert.equal(opts[1].classList.contains('sel'), true);
    assert.equal(opts[0].classList.contains('sel'), false);
  } finally {
    page.close();
  }
});

// Bug (#4575 D4 / E2): appendRichText() omitted sessionHost, so remote-host file://<host>/... links
// in docked question bodies and choice descriptions fell back to plain text showing the raw address.
test('docked question card renders remote-host file:// links using sessionHost without showing the address', async () => {
  const prompt = {
    id: 'claude:ask-remote',
    rev: 1,
    kind: 'question',
    cli: 'claude',
    title: 'Review',
    command: '',
    body: 'See [notes.txt](file://build-box/tmp/notes.txt)',
    choices: [
      { id: '1', label: 'Open', description: 'Check [spec.txt](file://build-box/tmp/spec.txt)' },
      { id: '2', label: 'Skip', description: 'Ignore [bad.txt](file://other-box/tmp/bad.txt)' },
    ],
    multiSelect: false,
    allowOther: false,
  };
  const { router } = makeRouter({
    sessions: [sessionRow({ id: 'ct-remote', host: 'build-box' })],
    getPrompt: () => prompt,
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
    await openChat(page, 'ct-remote');
    const dock = page.doc.querySelector('.chat-prompt-dock');
    const bodyLink = dock.querySelector('.chat-prompt-body a.chat-file-link[data-file-link="1"]');
    assert.ok(bodyLink, 'question body must link matching remote-host file:// URL');
    assert.equal(bodyLink.textContent, 'notes.txt');
    assert.equal(bodyLink.getAttribute('href'), '/api/terms/ct-remote/file?path=%2Ftmp%2Fnotes.txt');
    assert.equal(dock.querySelector('.chat-prompt-body').textContent.includes('file://'), false);

    const opts = [...dock.querySelectorAll('.chat-prompt-opt')];
    const descLink = opts[0].querySelector('.chat-prompt-opt-desc a.chat-file-link[data-file-link="1"]');
    assert.ok(descLink, 'choice description must link matching remote-host file:// URL');
    assert.equal(descLink.textContent, 'spec.txt');
    assert.equal(descLink.getAttribute('href'), '/api/terms/ct-remote/file?path=%2Ftmp%2Fspec.txt');
    assert.equal(opts[0].querySelector('.chat-prompt-opt-desc').textContent.includes('file://'), false);

    assert.equal(opts[1].querySelector('.chat-prompt-opt-desc a'), null, 'non-matching host must remain plain text');
    assert.match(opts[1].querySelector('.chat-prompt-opt-desc').textContent, /bad\.txt \(file:\/\/other-box\/tmp\/bad\.txt\)/);
  } finally {
    page.close();
  }
});

// Bug (#4698): multi-question AskUserQuestion calls fell back to Waiting for input in TUI; they must step
// one question at a time with Back/Next/Submit answer, preserve answers across navigation/redraw/tab switch
// and 409 screen-mismatch errors, send one request on Submit, and pair each fold question with its answer.
test('multi-question card steps with Back/Next, preserves answers, submits once, handles 409, and pairs fold answers', async () => {
  const prompt = {
    id: 'claude:ask-multi:1234abcd',
    rev: 1,
    kind: 'question',
    cli: 'claude',
    title: 'Scope',
    command: '',
    body: 'Which scope?',
    choices: [
      { id: '1', label: 'UI', description: 'Board only' },
      { id: '2', label: 'API', description: 'Server only' },
    ],
    multiSelect: false,
    allowOther: true,
    questions: [
      {
        header: 'Scope',
        body: 'Which scope?',
        choices: [
          { id: '1', label: 'UI', description: 'Board only' },
          { id: '2', label: 'API', description: 'Server only' },
        ],
        multiSelect: false,
        allowOther: true,
      },
      {
        header: 'Colors',
        body: 'Pick colors:\nhttps://example.com/palette',
        choices: [
          { id: '1', label: 'Red', description: 'Warm **tone**' },
          { id: '2', label: 'Blue', description: 'Cool' },
        ],
        multiSelect: true,
        allowOther: true,
      },
      {
        header: 'Note',
        body: 'Add a note?',
        choices: [
          { id: '1', label: 'None', description: '' },
          { id: '2', label: 'Link', description: '' },
        ],
        multiSelect: false,
        allowOther: true,
      },
    ],
  };
  const events = [
    {
      id: 'prompt:mq-done',
      kind: 'prompt',
      rev: 1,
      role: 'assistant',
      promptId: 'mq-done',
      tool: 'AskUserQuestion',
      text: 'Which scope?\n\nPick colors:\nhttps://example.com/palette',
      questions: [
        { header: 'Scope', question: 'Which scope?' },
        { header: 'Colors', question: 'Pick colors:\nhttps://example.com/palette' },
      ],
    },
    {
      id: 'tool:mq-done',
      kind: 'tool',
      rev: 2,
      role: 'assistant',
      callId: 'mq-done',
      tool: '',
      status: 'ok',
      output: 'User has answered your questions: "Which scope?"="API", "Pick colors:\nhttps://example.com/palette"="Red, Blue"',
    },
  ];
  const replies = [];
  let failNext = true;
  let curPrompt = prompt;
  const router = (url, opts) => {
    if (url === '/api/terms') {
      return jsonResp({
        mode: 'local', enrolled: true, unlocked: true,
        sessions: [sessionRow({ id: 'ct-mq' }), sessionRow({ id: 'ct-other', label: 'other' })],
        targets: [], foremen: [],
      });
    }
    if (url === '/api/terms/ticket' && opts?.method === 'POST') return jsonResp({ ticket: 'tk-1' });
    if (String(url).includes('/chat?')) {
      const sid = String(url).includes('ct-other') ? 'ct-other' : 'ct-mq';
      return jsonResp({ source: 'claude', sessionId: sid, paneId: '%1', cursor: 'c1', reset: false, events: sid === 'ct-mq' ? events : [], prompt: sid === 'ct-mq' ? curPrompt : null });
    }
    if (String(url).endsWith('/chat/reply') && opts?.method === 'POST') {
      replies.push(JSON.parse(opts.body));
      if (curPrompt?.cli === 'codex') {
        curPrompt = null;
        return new Response('Codex already received answer 1. Question 2 did not appear.', { status: 409 });
      }
      if (failNext) {
        failNext = false;
        return new Response('expected screen "Pick colors" did not appear', { status: 409 });
      }
      curPrompt = null;
      return jsonResp({ ok: true, consumed: true, keys: ['2', '1', '2', 'Right', '3', 'ship', 'Enter', '1'] });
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
  try {
    await openChat(page, 'ct-mq');
    const doc = page.doc;

    // Fold displays each question paired with its answer.
    const foldBody = doc.querySelector('.chat-fold.chat-prompt .chat-fold-body');
    const foldAnswers = [...foldBody.querySelectorAll('.chat-prompt-answer')].map((el) => el.textContent);
    assert.deepEqual(foldAnswers, ['API', 'Red, Blue']);

    // Question 1: shows 1 of 3, no Back button, Next disabled, Answer in Terminal present.
    const dock = doc.querySelector('.pane[data-session-id="ct-mq"] .chat-prompt-dock');
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '? 1 of 3 · Scope');
    assert.equal(dock.querySelector('.chat-prompt-back'), null);
    assert.equal(dock.querySelector('.chat-prompt-next').disabled, true);
    assert.ok(dock.querySelector('.chat-prompt-term-btn'));

    // Single-select tap selects without auto-advancing.
    dock.querySelectorAll('.chat-prompt-opt .chat-prompt-opt-hit')[1].click();
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '? 1 of 3 · Scope');
    assert.equal(dock.querySelector('.chat-prompt-next').disabled, false);
    assert.equal(replies.length, 0);

    // Move to Question 2: heading updates, Back appears, Markdown link renders, digit keys pick options.
    dock.querySelector('.chat-prompt-next').click();
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '? 2 of 3 · Colors');
    assert.ok(dock.querySelector('.chat-prompt-back'));
    assert.equal(dock.querySelector('.chat-prompt-body a.chat-link').getAttribute('href'), 'https://example.com/palette');
    const input = doc.querySelector('.pane[data-session-id="ct-mq"] .chat-input');
    input.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: '1', bubbles: true, cancelable: true }));
    input.dispatchEvent(new page.w.KeyboardEvent('keydown', { key: '2', bubbles: true, cancelable: true }));
    assert.equal(dock.querySelectorAll('.chat-prompt-opt.sel').length, 2);
    assert.equal(replies.length, 0);

    // Switch to another tab and back: step 2 and answers stay.
    doc.querySelector('#srail-list .sitem[data-session-id="ct-other"]').click();
    await settle();
    doc.querySelector('#srail-list .sitem[data-session-id="ct-mq"]').click();
    await settle();
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '? 2 of 3 · Colors');
    assert.equal(dock.querySelectorAll('.chat-prompt-opt.sel').length, 2);

    // Back preserves Q1 answer, then Next returns to Q2 with both picks preserved.
    dock.querySelector('.chat-prompt-back').click();
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '? 1 of 3 · Scope');
    assert.equal(dock.querySelectorAll('.chat-prompt-opt')[1].classList.contains('sel'), true);
    dock.querySelector('.chat-prompt-next').click();
    assert.equal(dock.querySelectorAll('.chat-prompt-opt.sel').length, 2);

    // Move to Question 3: Submit replaces Next, fill Other text, verify zero requests before Submit.
    dock.querySelector('.chat-prompt-next').click();
    assert.equal(dock.querySelector('.chat-prompt-title').textContent, '? 3 of 3 · Note');
    assert.equal(dock.querySelector('.chat-prompt-next'), null);
    assert.equal(dock.querySelector('.chat-prompt-submit').disabled, true);
    const other = dock.querySelector('.chat-prompt-other');
    other.value = 'ship';
    other.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    assert.equal(dock.querySelector('.chat-prompt-submit').disabled, false);
    assert.equal(replies.length, 0);

    // First Submit hits 409 screen-mismatch: card stays open with answers, error, and Answer in Terminal.
    dock.querySelector('.chat-prompt-submit').click();
    await settle();
    await settle();
    assert.equal(replies.length, 1);
    assert.deepEqual(replies[0], {
      promptId: 'claude:ask-multi:1234abcd',
      rev: 1,
      action: 'submit',
      answers: [
        { choices: ['2'] },
        { choices: ['1', '2'] },
        { text: 'ship' },
      ],
      paneId: '%1',
    });
    assert.equal(dock.hidden, false);
    assert.equal(dock.querySelector('.chat-prompt-err').hidden, false);
    assert.match(dock.querySelector('.chat-prompt-err').textContent, /expected screen/i);
    assert.equal(dock.querySelector('.chat-prompt-other').value, 'ship');
    assert.ok(dock.querySelector('.chat-prompt-term-btn'));

    // Retry succeeds and clears card.
    dock.querySelector('.chat-prompt-submit').click();
    await settle();
    await settle();
    assert.equal(replies.length, 2);
    assert.equal(dock.hidden, true);

    // After a partial Codex reply, a null poll after Back must keep the error and both drafts.
    curPrompt = { ...prompt, cli: 'codex', id: 'codex:ask', questions: [prompt.questions[0], prompt.questions[2]] };
    await cycleChat(page);
    dock.querySelector('.chat-prompt-opt-hit').click();
    dock.querySelector('.chat-prompt-next').click();
    dock.querySelector('.chat-prompt-opt-hit').click();
    dock.querySelector('.chat-prompt-submit').click();
    await settle();
    dock.querySelector('.chat-prompt-back').click();
    await cycleChat(page);
    assert.ok(dock.querySelector('.chat-prompt-opt.sel'));
    dock.querySelector('.chat-prompt-opt-hit').click();
    dock.querySelector('.chat-prompt-next').click();
    assert.ok(dock.querySelector('.chat-prompt-opt.sel'));
    const draft = dock.querySelector('.chat-prompt-other');
    draft.value = 'later';
    draft.dispatchEvent(new page.w.Event('input', { bubbles: true }));
    assert.match(dock.querySelector('.chat-prompt-err').textContent, /already received answer 1/);
  } finally {
    page.close();
  }
});

// What the page gets for a Claude question: the real hook writes it (on the tmux stub) and the real server reads it.
function promptThroughHook(dir, toolUseId, question) {
  const root = path.join(HERE, '..', '..', '..');
  const sockDir = path.join(dir, 'conveyor-term');
  const opts = path.join(dir, 'opts');
  const run = (cmd, args, more) => {
    const r = spawnSync(cmd, args, { encoding: 'utf8', ...more });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout;
  };
  if (!fs.existsSync(sockDir)) {
    fs.mkdirSync(sockDir);
    // Bound by a relative name: a long temporary path is over the limit of a socket address.
    run('python3', ['-S', '-c', 'import socket; socket.socket(socket.AF_UNIX).bind("tmux.sock")'], { cwd: sockDir });
  }
  const env = {
    PATH: process.env.PATH,
    HOME: dir,
    TMUX: `${path.join(sockDir, 'tmux.sock')},1,0`,
    TMUX_PANE: '%1',
    CONVEYOR_TERM_TMUX_BIN: path.join(root, 'hooks', 'term-state-tmux.helpers.sh'),
    TERM_STATE_TEST_OPTS: opts,
    TERM_STATE_TEST_LOG: path.join(dir, 'tmux.log'),
  };
  const options = ['One', 'Two', 'Three', 'Four'].map((label) => ({ label, description: `I stop ${label}` }));
  const hook = (event, data) => run('bash', [path.join(root, 'hooks', 'term-state.sh'), 'claude', event], {
    env,
    input: JSON.stringify({ session_id: 's1', ...data }),
  });
  hook('SessionStart', {});
  const questions = Array.isArray(question) ? question : [{ question, options }];
  hook('PreToolUse', { tool_use_id: toolUseId, tool_name: 'AskUserQuestion', tool_input: { questions } });
  const read = 'import json, sys; from dashboard_server_term_prompt import normalize_prompt; '
    + 'print(json.dumps(normalize_prompt(sys.stdin.read().strip())))';
  return JSON.parse(run('python3', ['-c', read], {
    env: { PATH: process.env.PATH, PYTHONPATH: path.join(root, '.claude', 'scripts'), PYTHONDONTWRITEBYTECODE: '1', PYTHONUTF8: '1' },
    input: fs.readFileSync(path.join(opts, '@conveyor_agent_prompt'), 'utf8'),
  }));
}

// Bugs (#4828): a long question lost its end at 800 in the hook, the server and the page; a list that starts at 3 showed
// 1 and 2; and a card that is drawn again must stay where the reader scrolled it, while a new question opens at its top.
test('a long question from the real hook shows its whole text and list numbers, and keeps its scroll position', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cq-'));
  let page;
  try {
    const longOptions = ['One', 'Two', 'Three', 'Four'].map((label, i) => ({ label, description: 'é'.repeat(i ? 601 : 400) }));
    let prompt = promptThroughHook(dir, 'tu-1', [{
      question: `Which do I stop?\n\n3. Third\n4. Fourth\n\n${'word '.repeat(300)}lastword`, options: longOptions,
    }]);
    const { router } = makeRouter({ sessions: [sessionRow({ id: 'ct-l' })], getPrompt: () => prompt });
    page = await bootTerminalPage({
      width: 390,
      fetchHandler: router,
      setup: (w) => {
        loadStatusAndLinks(w);
        w.localStorage.setItem('conveyor-terminal-prefs-1', JSON.stringify({ viewMode: 'chat' }));
      },
    });
    await openChat(page, 'ct-l');
    const dock = page.doc.querySelector('.chat-prompt-dock');
    const body = () => dock.querySelector('.chat-prompt-body').textContent;
    const view = async (mode) => {
      page.doc.querySelector(`#mobile-view-toggle button[data-view-mode="${mode}"]`).click();
      await settle();
      await settle();
    };
    assert.ok(body().endsWith('lastword'), body().slice(-60));
    const rows = dock.querySelectorAll('.chat-prompt-opt-desc');
    assert.ok(rows[0].textContent.includes('é'.repeat(400)), 'a 400-character option was cut');
    assert.ok(rows[1].textContent.includes('é'.repeat(599) + '…'), 'a cut option lost its ending');
    assert.equal(dock.querySelector('.chat-prompt-body ol').start, 3);
    assert.equal(dock.querySelectorAll('.chat-prompt-opt').length, 4);

    dock.scrollTop = 120;
    dock.dispatchEvent(new page.w.Event('scroll'));
    await view('terminal');
    dock.scrollTop = 0; // A browser does this to an emptied card; jsdom has no layout.
    await view('chat');
    assert.equal(dock.scrollTop, 120, 'the same question stays where it was');

    prompt = promptThroughHook(dir, 'tu-2', `New question\n\n\`\`\`sh\n${'word '.repeat(1800)}\n\`\`\``);
    await view('terminal');
    await view('chat');
    assert.ok(body().startsWith('New question'), body().slice(0, 60));
    assert.ok(body().endsWith('…\nThe rest is in Term.'), body().slice(-60));
    // Bug: the cut takes the closing fence, so the code block, and Copy code with it, took in the line on the cut.
    assert.doesNotMatch(dock.querySelector('.chat-prompt-body pre').textContent, /…|The rest/);
    assert.equal(dock.scrollTop, 0, 'a new question opens at its top');

    // Copy code lost a literal ending that looked like a truncation notice.
    prompt = promptThroughHook(dir, 'tu-3', 'Short question\n\n```sh\nWait…\nThe rest is in Term.');
    await view('terminal');
    await view('chat');
    assert.match(dock.querySelector('.chat-prompt-body pre').textContent, /Wait…\nThe rest is in Term\./);

    // Copy code included the cut notice when oversized labels forced the single-body fallback.
    const options = Array.from({ length: 12 }, () => ({ label: '"'.repeat(200) }));
    const first = 'Run\n\n```sh\n' + 'a'.repeat(300) + '\n```';
    prompt = promptThroughHook(dir, 'tu-4', [first, 'Two', 'Three', 'Four'].map((question) => ({ question, options })));
    await view('terminal');
    await view('chat');
    const fallback = dock.querySelector('.is-ambiguous');
    assert.match(fallback.querySelector('pre').textContent, /^a+\s*$/);
    assert.equal(fallback.querySelector('.chat-prompt-more').textContent, '…\nThe rest is in Term.');
  } finally {
    if (page) page.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
