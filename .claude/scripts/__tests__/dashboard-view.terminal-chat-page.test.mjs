// SPDX-License-Identifier: Apache-2.0
// jsdom tests for Chat older-message paging, scroll anchoring, live-poll concurrency, and empty/error states.
import test from 'node:test';
import assert from 'node:assert/strict';
import { bootTerminalPage, jsonResp, installFakeTimers } from './dashboard-view.terminal-helpers.mjs';
import { settle } from './dashboard-view.helpers.mjs';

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

function makeEvents(start, count) {
  const out = [];
  for (let i = start; i < start + count; i += 1) {
    out.push({
      id: `e${i}:0`,
      kind: i % 2 === 0 ? 'user' : 'assistant',
      rev: 1,
      role: i % 2 === 0 ? 'user' : 'assistant',
      ts: '2026-12-30T05:00:00Z',
      text: `msg-${i}`,
    });
  }
  return out;
}

function textResp(body, status, headers = {}) {
  return {
    ok: status >= 200 && status < 300,
    status,
    headers: { get: (k) => headers[String(k).toLowerCase()] || '' },
    json: async () => JSON.parse(body),
    text: async () => body,
  };
}

function setMetrics(el, { scrollHeight, clientHeight, scrollTop }) {
  Object.defineProperty(el, 'scrollHeight', { configurable: true, get: () => scrollHeight });
  Object.defineProperty(el, 'clientHeight', { configurable: true, get: () => clientHeight });
  let top = scrollTop;
  Object.defineProperty(el, 'scrollTop', {
    configurable: true,
    get: () => top,
    set: (v) => { top = v; },
  });
}

// Bug it catches (#4552 D1/D3): scrolling near the top failed to load older pages in order,
// lost scroll position on prepend, or omitted Start of the session / Try again states.
test('Chat loads 700 events across 3 older pages, anchors top message, handles failure retry, and shows Start of the session', async () => {
  const all = makeEvents(0, 700);
  const requests = [];
  let failOnce = true;

  const page = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-001&view=chat',
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow()], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      if (String(url).includes('/chat?')) {
        requests.push(String(url));
        if (String(url).includes('tail=1')) {
          return jsonResp({ source: 'claude', cursor: 'live-1', reset: false, hasMore: true, beforeCursor: 'bc-500', events: all.slice(500, 700) });
        }
        if (String(url).includes('before=bc-500')) {
          if (failOnce) {
            failOnce = false;
            return textResp('temporary failure', 502);
          }
          return jsonResp({ source: 'claude', cursor: '', reset: false, hasMore: true, beforeCursor: 'bc-300', events: all.slice(300, 500) });
        }
        if (String(url).includes('before=bc-300')) {
          return jsonResp({ source: 'claude', cursor: '', reset: false, hasMore: true, beforeCursor: 'bc-100', events: all.slice(100, 300) });
        }
        if (String(url).includes('before=bc-100')) {
          return jsonResp({ source: 'claude', cursor: '', reset: false, hasMore: false, beforeCursor: null, events: all.slice(0, 100) });
        }
        return jsonResp({ source: 'claude', cursor: 'live-1', reset: false, hasMore: false, beforeCursor: null, events: [] });
      }
      return jsonResp({}, 404);
    },
  });
  try {
    const { w, doc } = page;
    await settle();
    await settle();
    const stream = doc.querySelector('.pane[data-session-id="ct-001"] .chat-stream');
    const visibleIds = () => [...stream.querySelectorAll('[data-ev-id]')].map((el) => el.dataset.evId);
    assert.equal(visibleIds().length, 200);
    assert.equal(visibleIds()[0], 'e500:0');
    assert.equal(visibleIds().at(-1), 'e699:0');
    assert.equal(stream.querySelector('.chat-page-status'), null);

    // Scroll within one screen of the top (scrollTop <= clientHeight); first load fails.
    setMetrics(stream, { scrollHeight: 4000, clientHeight: 500, scrollTop: 300 });
    stream.dispatchEvent(new w.Event('scroll'));
    await settle();
    await settle();
    const errLine = stream.querySelector('.chat-page-status.is-error');
    assert.ok(errLine, 'failed older load must show error status line');
    assert.match(errLine.textContent, /Could not load older messages/);
    const retryBtn = errLine.querySelector('.chat-page-retry');
    assert.ok(retryBtn);
    assert.equal(retryBtn.textContent, 'Try again');

    // Mock scrollHeight growing by 2000px on prepend to verify scroll-anchor fallback keeps message in place.
    let sh = 4000;
    Object.defineProperty(stream, 'scrollHeight', { configurable: true, get: () => sh });
    const origAppend = stream.append.bind(stream);
    stream.append = (...args) => {
      sh += 2000;
      return origAppend(...args);
    };

    // Click Try again -> loads 300..499 and preserves scrollTop relative to the prepended height.
    retryBtn.click();
    await settle();
    await settle();
    assert.equal(visibleIds().length, 400);
    assert.equal(visibleIds()[0], 'e300:0');
    assert.equal(stream.scrollTop, 2300, 'scrollTop must shift by prepended height to keep top message in place');

    // Two more scrolls load 100..299 and 0..99, ending with Start of the session.
    // Simulate real browser behavior where textContent = '' clamps scrollTop to 0 and rects depend on scrollTop,
    // so adding prevScrollTop instead of stream.scrollTop would overshoot by prevScrollTop (bug E1).
    const streamTop = 100;
    const anchorContentY = 420;
    let prependedPx = 0;
    stream.getBoundingClientRect = () => ({ top: streamTop, bottom: streamTop + 500, height: 500 });
    const origAnchor = stream.querySelector('[data-ev-id="e300:0"]');
    origAnchor.getBoundingClientRect = () => {
      const top = streamTop + anchorContentY - stream.scrollTop;
      return { top, bottom: top + 40, height: 40 };
    };
    const origDesc = Object.getOwnPropertyDescriptor(w.Node.prototype, 'textContent');
    Object.defineProperty(stream, 'textContent', {
      configurable: true,
      get() { return origDesc.get.call(this); },
      set(v) {
        if (v === '') stream.scrollTop = 0;
        return origDesc.set.call(this, v);
      },
    });
    const origAppend2 = stream.append.bind(stream);
    stream.append = (...args) => {
      prependedPx = 2000;
      const res = origAppend2(...args);
      const nextAnchor = stream.querySelector('[data-ev-id="e300:0"]');
      if (nextAnchor) {
        nextAnchor.getBoundingClientRect = () => {
          const top = streamTop + anchorContentY + prependedPx - stream.scrollTop;
          return { top, bottom: top + 40, height: 40 };
        };
      }
      return res;
    };
    stream.scrollTop = 300;
    stream.dispatchEvent(new w.Event('scroll'));
    await settle();
    await settle();
    assert.equal(stream.scrollTop, 2300, 'rect-based anchor must add delta to current scrollTop (0), not prevScrollTop (300)');
    assert.equal(stream.querySelector('[data-ev-id="e300:0"]').getBoundingClientRect().top, streamTop + 120);
    delete stream.textContent;
    stream.append = origAppend;
    delete stream.getBoundingClientRect;
    stream.scrollTop = 100;
    stream.dispatchEvent(new w.Event('scroll'));
    await settle();
    await settle();

    assert.equal(visibleIds().length, 700);
    assert.deepEqual(visibleIds(), all.map((e) => e.id));
    const startLine = stream.querySelector('.chat-page-status.is-start');
    assert.ok(startLine);
    assert.equal(startLine.textContent, 'Start of the session');
    assert.equal(requests.filter((u) => u.includes('before=bc-500')).length, 2);
  } finally {
    page.close();
  }
});

// Bug it catches (#4552 D2/D3): live message arriving during an in-flight older load duplicated or
// disappeared, Loading older messages did not display while pending, or reset failed to discard stale page.
test('live messages during older load appear once at end, live cursor stays intact, and reset discards stale older page', async () => {
  let resolveOlder1;
  let resolveOlder2;
  const older1Promise = new Promise((r) => { resolveOlder1 = r; });
  const older2Promise = new Promise((r) => { resolveOlder2 = r; });
  const requestedUrls = [];

  let timers;
  const page = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-001&view=chat',
    setup: (w) => { timers = installFakeTimers(w); },
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow()], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      const u = String(url);
      if (u.includes('/chat?')) requestedUrls.push(u);
      if (u.includes('tail=1')) {
        return jsonResp({ source: 'claude', cursor: 'live-1', reset: false, hasMore: true, beforeCursor: 'bc-1', events: makeEvents(10, 5) });
      }
      if (u.includes('before=bc-1')) return older1Promise;
      if (u.includes('before=bc-2')) return older2Promise;
      if (u.includes('cursor=live-1')) {
        return jsonResp({ source: 'claude', cursor: 'live-2', reset: false, hasMore: false, beforeCursor: null, events: makeEvents(15, 1) });
      }
      if (u.includes('cursor=live-2')) {
        return jsonResp({ source: 'claude', cursor: 'live-3', reset: true, hasMore: false, beforeCursor: null, events: makeEvents(90, 2) });
      }
      return jsonResp({ source: 'claude', cursor: 'live-3', reset: false, hasMore: false, beforeCursor: null, events: [] });
    },
  });
  try {
    const { w, doc } = page;
    await settle();
    await settle();
    const stream = doc.querySelector('.pane[data-session-id="ct-001"] .chat-stream');
    const ids = () => [...stream.querySelectorAll('[data-ev-id]')].map((el) => el.dataset.evId);
    setMetrics(stream, { scrollHeight: 2000, clientHeight: 500, scrollTop: 50 });

    // Start before=bc-1 and verify quiet loading status appears.
    stream.dispatchEvent(new w.Event('scroll'));
    await settle();
    assert.equal(stream.querySelector('.chat-page-status.is-loading')?.textContent, 'Loading older messages');

    // Fire live poll while before=bc-1 is still in flight; msg-15 arrives with cursor live-2.
    timers.flush(5000);
    await settle();
    await settle();
    assert.equal(ids().at(-1), 'e15:0');

    // Now resolve before=bc-1; live message stays once at the end and cursor remains live-2.
    resolveOlder1(jsonResp({ source: 'claude', cursor: 'wrong-cur', reset: false, hasMore: true, beforeCursor: 'bc-2', events: makeEvents(5, 5) }));
    await settle();
    await settle();
    assert.deepEqual(ids(), makeEvents(5, 11).map((e) => e.id));

    // Start before=bc-2, then live poll with cursor=live-2 (proving live cursor was preserved!) returns reset=true.
    stream.scrollTop = 50;
    stream.dispatchEvent(new w.Event('scroll'));
    await settle();
    timers.flush(5000);
    await settle();
    await settle();
    assert.ok(requestedUrls.some((u) => u.includes('cursor=live-2')), 'before response must not overwrite live cursor');
    assert.deepEqual(ids(), ['e90:0', 'e91:0']);

    // Resolving the stale before=bc-2 response must be discarded.
    resolveOlder2(jsonResp({ source: 'claude', cursor: '', reset: false, hasMore: true, beforeCursor: 'bc-3', events: makeEvents(0, 5) }));
    await settle();
    await settle();
    assert.deepEqual(ids(), ['e90:0', 'e91:0']);
    assert.equal(stream.querySelector('.chat-page-status.is-start')?.textContent, 'Start of the session');
  } finally {
    page.close();
  }
});

// Bug it catches (#4552 D5): missing transcript showed raw "Antigravity transcript not found" error banner,
// shells without an agent had no Open Terminal button, and unrelated errors lost their text.
test('missing transcript hides Antigravity error, shell offers Open Terminal, and other errors keep their text', async () => {
  // 1. Missing Antigravity transcript (no header, raw 404 body).
  const p1 = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-agy&view=chat',
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow({ id: 'ct-agy', cli: 'antigravity' })], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      if (String(url).includes('/chat?')) {
        return textResp('Antigravity transcript not found', 404);
      }
      return jsonResp({}, 404);
    },
  });
  try {
    await settle();
    await settle();
    const pane = p1.doc.querySelector('.pane[data-session-id="ct-agy"]');
    const chatArea = pane.querySelector('.pane-chat');
    assert.equal(pane.querySelector('.chat-error').hidden, true);
    assert.match(chatArea.textContent, /No conversation yet/);
    assert.match(chatArea.textContent, /Messages show here when the agent starts\./);
    assert.doesNotMatch(chatArea.textContent, /Antigravity/i);
  } finally {
    p1.close();
  }

  // 2. Shell without agent (400 X-Chat-Error-Reason: chat-unsupported) shows Open Terminal button.
  const p2 = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-sh&view=chat',
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow({ id: 'ct-sh', cli: 'claude' })], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      if (String(url).includes('/chat?')) {
        return textResp('chat transcript is not supported for this session', 400, { 'x-chat-error-reason': 'chat-unsupported' });
      }
      return jsonResp({}, 404);
    },
  });
  try {
    await settle();
    await settle();
    const pane = p2.doc.querySelector('.pane[data-session-id="ct-sh"]');
    assert.equal(pane.querySelector('.chat-error').hidden, true);
    assert.match(pane.textContent, /This session has no agent\. Use the terminal view\./);
    const btn = pane.querySelector('.chat-empty-btn');
    assert.ok(btn);
    assert.equal(btn.textContent, 'Open Terminal');
    btn.click();
    await settle();
    assert.equal(pane.classList.contains('is-chat-open'), false);
  } finally {
    p2.close();
  }

  // 3. Other error (404 terminal session not found) keeps its own text in errBanner.
  const p3 = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-gone&view=chat',
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow({ id: 'ct-gone', cli: 'claude' })], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      if (String(url).includes('/chat?')) {
        return textResp('terminal session not found: ct-gone', 404);
      }
      return jsonResp({}, 404);
    },
  });
  try {
    await settle();
    await settle();
    const err = p3.doc.querySelector('.pane[data-session-id="ct-gone"] .chat-error');
    assert.equal(err.hidden, false);
    assert.equal(err.textContent, 'terminal session not found: ct-gone');
  } finally {
    p3.close();
  }
});

// Bug it catches (#4552 E4): hiding the tab while an older-page request is in flight canceled the request
// in stopPolling() without removing the "Loading older messages" status element, leaving it stuck on screen.
test('hiding tab cancels in-flight older load and clears Loading older messages status immediately', async () => {
  let resolveOlder;
  const olderPromise = new Promise((r) => { resolveOlder = r; });
  const page = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-001&view=chat',
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow()], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      const u = String(url);
      if (u.includes('tail=1')) {
        return jsonResp({ source: 'claude', cursor: 'live-1', reset: false, hasMore: true, beforeCursor: 'bc-1', events: makeEvents(10, 5) });
      }
      if (u.includes('before=bc-1')) return olderPromise;
      return jsonResp({ source: 'claude', cursor: 'live-1', reset: false, hasMore: false, beforeCursor: null, events: [] });
    },
  });
  try {
    const { w, doc } = page;
    await settle();
    await settle();
    const stream = doc.querySelector('.pane[data-session-id="ct-001"] .chat-stream');
    setMetrics(stream, { scrollHeight: 2000, clientHeight: 500, scrollTop: 50 });

    stream.dispatchEvent(new w.Event('scroll'));
    await settle();
    assert.equal(stream.querySelector('.chat-page-status.is-loading')?.textContent, 'Loading older messages');

    Object.defineProperty(doc, 'hidden', { configurable: true, get: () => true });
    Object.defineProperty(doc, 'visibilityState', { configurable: true, get: () => 'hidden' });
    doc.dispatchEvent(new w.Event('visibilitychange'));
    assert.equal(stream.querySelector('.chat-page-status.is-loading'), null, 'stopPolling must clear stuck loading line');

    Object.defineProperty(doc, 'hidden', { configurable: true, get: () => false });
    Object.defineProperty(doc, 'visibilityState', { configurable: true, get: () => 'visible' });
    doc.dispatchEvent(new w.Event('visibilitychange'));
    await settle();
    await settle();
    assert.equal(stream.querySelector('.chat-page-status.is-loading'), null);

    // Late response for the canceled request must be ignored.
    resolveOlder(jsonResp({ source: 'claude', cursor: '', reset: false, hasMore: false, beforeCursor: null, events: makeEvents(0, 5) }));
    await settle();
    await settle();
    assert.equal(stream.querySelectorAll('[data-ev-id]').length, 5);
    assert.equal(stream.querySelector('.chat-page-status.is-loading'), null);
  } finally {
    page.close();
  }
});

// Bug it catches (#4552 D4): Find in Chat always called adapter.findNext and reported No matches,
// did not mark matches or open closed folds, failed to honor case/regex/navigation, or left marks on close.
test('Chat Find marks matches, shows 1 / 2, opens closed folds, supports nav/case/regex, avoids terminal adapter, and clears on close', async () => {
  const events = [
    { id: 'u1:0', kind: 'user', rev: 1, role: 'user', ts: '2026-12-30T05:00:00Z', text: 'Please check Alpha token' },
    {
      id: 't1:0',
      kind: 'tool',
      rev: 1,
      tool: 'bash',
      status: 'ok',
      ts: '2026-12-30T05:00:01Z',
      input: { command: 'echo check' },
      output: 'found alpha match inside fold',
    },
    { id: 'a1:0', kind: 'assistant', rev: 1, role: 'assistant', ts: '2026-12-30T05:00:02Z', text: 'Done reviewing.' },
  ];
  const page = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-001&view=chat',
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow()], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      const u = String(url);
      if (u.includes('tail=1')) {
        return jsonResp({ source: 'claude', cursor: 'live-1', reset: false, hasMore: false, beforeCursor: null, events });
      }
      return jsonResp({ source: 'claude', cursor: 'live-1', reset: false, hasMore: false, beforeCursor: null, events: [] });
    },
  });
  try {
    const { w, doc, adapters } = page;
    await settle();
    await settle();
    const stream = doc.querySelector('.pane[data-session-id="ct-001"] .chat-stream');
    const findBar = doc.getElementById('find-bar');
    const findInput = doc.getElementById('find-input');
    const findStatus = doc.getElementById('find-status');
    const btnFind = doc.getElementById('btn-find');
    const btnCase = doc.getElementById('btn-find-case');
    const btnRegex = doc.getElementById('btn-find-regex');
    const btnPrev = doc.getElementById('btn-find-prev');
    const btnNext = doc.getElementById('btn-find-next');
    const btnOlder = doc.getElementById('btn-find-older');

    const runFold = stream.querySelector('details.chat-run-fold');
    const stepFold = stream.querySelector('details.chat-step');
    assert.equal(runFold.open, false);
    assert.equal(stepFold.open, false);

    const findCallsBefore = adapters[0].findCalls.length;
    const clearCallsBefore = adapters[0].clearSearchCalls;

    btnFind.click();
    assert.equal(findBar.hidden, false);
    assert.equal(btnOlder.hidden, true, 'Search older messages stays hidden when hasMore is false');

    // Case-insensitive search finds both "Alpha" and "alpha".
    findInput.value = 'alpha';
    findInput.dispatchEvent(new w.Event('input'));
    let marks = [...stream.querySelectorAll('mark.chat-find-hit')];
    assert.equal(marks.length, 2);
    assert.equal(findStatus.textContent, '1 / 2');
    assert.equal(marks[0].textContent, 'Alpha');
    assert.ok(marks[0].classList.contains('is-active'));
    assert.equal(adapters[0].findCalls.length, findCallsBefore, 'Chat Find must not call terminal adapter');

    // Next match navigates to hit inside closed nested folds and opens both folds.
    btnNext.click();
    assert.equal(findStatus.textContent, '2 / 2');
    assert.equal(marks[1].textContent, 'alpha');
    assert.ok(marks[1].classList.contains('is-active'));
    assert.equal(runFold.open, true, 'outer tool-run fold must open');
    assert.equal(stepFold.open, true, 'inner step fold must open');

    // Previous wraps / steps back to 1 / 2.
    btnPrev.click();
    assert.equal(findStatus.textContent, '1 / 2');
    assert.ok(marks[0].classList.contains('is-active'));

    // Wrap backward from 1 / 2 to 2 / 2.
    btnPrev.click();
    assert.equal(findStatus.textContent, '2 / 2');

    // Case-sensitive toggle restricts to lowercase "alpha".
    btnCase.click();
    marks = [...stream.querySelectorAll('mark.chat-find-hit')];
    assert.equal(marks.length, 1);
    assert.equal(findStatus.textContent, '1 / 1');
    assert.equal(marks[0].textContent, 'alpha');

    // Regex toggle supports regex, reports Invalid regex cleanly, and ignores zero-length matches safely.
    btnCase.click();
    btnRegex.click();
    findInput.value = 'Alp..';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(stream.querySelectorAll('mark.chat-find-hit').length, 2);
    assert.equal(findStatus.textContent, '1 / 2');

    findInput.value = '[bad';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(stream.querySelectorAll('mark.chat-find-hit').length, 0);
    assert.equal(findStatus.textContent, 'Invalid regex');
    assert.ok(findStatus.classList.contains('err'));

    findInput.value = '^';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(stream.querySelectorAll('mark.chat-find-hit').length, 0);
    assert.equal(findStatus.textContent, 'No matches');

    // Re-apply valid search, confirm Chrome status lines are excluded, and close clears marks + restores focus to Find button.
    btnRegex.click();
    findInput.value = 'Start of the session';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(findStatus.textContent, 'No matches', 'chrome status text must not be matched as a message');

    findInput.value = 'alpha';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(stream.querySelectorAll('mark.chat-find-hit').length, 2);
    findInput.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(findBar.hidden, true);
    assert.equal(stream.querySelectorAll('mark.chat-find-hit').length, 0);
    assert.equal(doc.activeElement, btnFind);
    assert.equal(adapters[0].clearSearchCalls, clearCallsBefore, 'closing Chat Find must not clear terminal adapter');
  } finally {
    page.close();
  }
});

// Bug it catches (#4552 D4): Search older messages did not load pages one by one until finding a match
// or reaching the start of the session, or failed to surface older-page load errors and live re-renders.
test('Chat Find Search older messages pages one at a time until match or start, handles failure, and preserves marks on live poll', async () => {
  const requested = [];
  let failOnce = true;
  let timers;
  const page = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-001&view=chat',
    setup: (w) => { timers = installFakeTimers(w); },
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow()], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      const u = String(url);
      if (u.includes('/chat?')) requested.push(u);
      if (u.includes('tail=1')) {
        return jsonResp({
          source: 'claude',
          cursor: 'live-1',
          reset: false,
          hasMore: true,
          beforeCursor: 'bc-1',
          events: [{ id: 'e3:0', kind: 'assistant', rev: 1, role: 'assistant', ts: '2026-12-30T05:00:03Z', text: 'latest row' }],
        });
      }
      if (u.includes('before=bc-1')) {
        if (failOnce) {
          failOnce = false;
          return textResp('boom', 502);
        }
        return jsonResp({
          source: 'claude',
          cursor: '',
          reset: false,
          hasMore: true,
          beforeCursor: 'bc-2',
          events: [{ id: 'e2:0', kind: 'user', rev: 1, role: 'user', ts: '2026-12-30T05:00:02Z', text: 'middle row' }],
        });
      }
      if (u.includes('before=bc-2')) {
        return jsonResp({
          source: 'claude',
          cursor: '',
          reset: false,
          hasMore: true,
          beforeCursor: 'bc-3',
          events: [{ id: 'e1:0', kind: 'assistant', rev: 1, role: 'assistant', ts: '2026-12-30T05:00:01Z', text: 'ancient needle here' }],
        });
      }
      if (u.includes('before=bc-3')) {
        return jsonResp({
          source: 'claude',
          cursor: '',
          reset: false,
          hasMore: false,
          beforeCursor: null,
          events: [{ id: 'e0:0', kind: 'user', rev: 1, role: 'user', ts: '2026-12-30T05:00:00Z', text: 'first row' }],
        });
      }
      if (u.includes('cursor=live-1')) {
        return jsonResp({
          source: 'claude',
          cursor: 'live-2',
          reset: false,
          hasMore: false,
          beforeCursor: null,
          events: [{ id: 'e4:0', kind: 'assistant', rev: 1, role: 'assistant', ts: '2026-12-30T05:00:04Z', text: 'new needle arrived' }],
        });
      }
      return jsonResp({ source: 'claude', cursor: 'live-2', reset: false, hasMore: false, beforeCursor: null, events: [] });
    },
  });
  try {
    const { w, doc } = page;
    await settle();
    await settle();
    const stream = doc.querySelector('.pane[data-session-id="ct-001"] .chat-stream');
    const findInput = doc.getElementById('find-input');
    const findStatus = doc.getElementById('find-status');
    const btnOlder = doc.getElementById('btn-find-older');

    doc.getElementById('btn-find').click();
    assert.equal(btnOlder.hidden, false);

    findInput.value = 'needle';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(findStatus.textContent, 'No matches');

    // First click fails on bc-1 -> surfaces error and keeps button enabled for retry.
    btnOlder.click();
    await settle();
    await settle();
    assert.equal(findStatus.textContent, 'Could not load older messages');
    assert.ok(findStatus.classList.contains('err'));
    assert.equal(btnOlder.hidden, false);
    assert.equal(btnOlder.disabled, false);

    // Retry loads bc-1 (no match), then bc-2 (finds needle), and stops before bc-3.
    btnOlder.click();
    await settle();
    await settle();
    await settle();
    await settle();
    assert.equal(findStatus.textContent, '1 / 1');
    assert.equal(stream.querySelectorAll('mark.chat-find-hit').length, 1);
    assert.equal(requested.some((u) => u.includes('before=bc-3')), false, 'must stop once match is found');
    assert.equal(btnOlder.hidden, false);

    // Live poll adds a second needle; re-render preserves and updates marks.
    timers.flush(5000);
    await settle();
    await settle();
    assert.equal(stream.querySelectorAll('mark.chat-find-hit').length, 2);
    assert.equal(findStatus.textContent, '1 / 2');

    // Search for a missing word and click Search older messages -> exhausts bc-3 and hides button.
    findInput.value = 'never-present';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(findStatus.textContent, 'No matches');
    btnOlder.click();
    await settle();
    await settle();
    assert.equal(requested.some((u) => u.includes('before=bc-3')), true);
    assert.equal(btnOlder.hidden, true, 'must hide once start of session is reached');
    assert.equal(findStatus.textContent, 'No matches');

    // Switching from Chat to Terminal closes Find and clears Chat marks.
    findInput.value = 'needle';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(stream.querySelectorAll('mark.chat-find-hit').length, 2);
    doc.querySelector('#view-toggle button[data-view-mode="terminal"]').click();
    assert.equal(doc.getElementById('find-bar').hidden, true);
    assert.equal(stream.querySelectorAll('mark.chat-find-hit').length, 0);
  } finally {
    page.close();
  }
});

// Bug it catches (#4552 D6): History with alternateOn true and no scrollback lines showed a dead empty
// message with no way to open Chat; non-chat sessions must not offer a broken Open Chat button.
test('History with alternateOn true and no lines shows Open Chat for chat sessions, hides it for shells, and preserves recorded lines', async () => {
  const sessions = [
    sessionRow({ id: 'ct-chat', label: 'chat session', chatSupported: true }),
    sessionRow({ id: 'ct-shell', kind: 'shell-local', cli: 'shell', label: 'shell session', chatSupported: false }),
    sessionRow({ id: 'ct-lines', label: 'lines session', chatSupported: true }),
  ];
  const page = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-chat&view=terminal',
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions, targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      const u = String(url);
      if (u === '/api/terms/ct-chat/history?lines=2000' || u === '/api/terms/ct-shell/history?lines=2000') {
        return jsonResp({ lines: [], historySize: 0, alternateOn: true });
      }
      if (u === '/api/terms/ct-lines/history?lines=2000') {
        return jsonResp({ lines: ['recorded line one'], historySize: 1, alternateOn: true });
      }
      if (u.includes('/chat?')) {
        return jsonResp({ source: 'claude', cursor: 'c1', reset: false, hasMore: false, beforeCursor: null, events: makeEvents(0, 1) });
      }
      return jsonResp({}, 404);
    },
  });
  try {
    const { doc } = page;
    await settle();
    await settle();
    const body = doc.getElementById('history-body');

    // Chat session with alternateOn true and no lines -> shows text and Open Chat button.
    doc.getElementById('btn-history').click();
    await settle();
    assert.match(body.textContent, /This program keeps its own history/);
    const openChatBtn = body.querySelector('.history-open-chat');
    assert.ok(openChatBtn, 'Open Chat button must appear for chat-supported session');
    assert.equal(openChatBtn.textContent, 'Open Chat');

    // Clicking Open Chat closes History and opens Chat for ct-chat.
    openChatBtn.click();
    await settle();
    await settle();
    assert.equal(doc.getElementById('history-ov').hidden, true);
    assert.equal(doc.getElementById('pane-host').hasAttribute('inert'), false);
    const chatPane = doc.querySelector('.pane[data-session-id="ct-chat"]');
    assert.ok(chatPane.classList.contains('is-chat-open'));
    assert.equal(chatPane.querySelectorAll('[data-ev-id]').length, 1);

    // Non-chat shell with alternateOn true and no lines -> shows text without Open Chat.
    doc.querySelector('#srail-list .sitem[data-session-id="ct-shell"]').click();
    await settle();
    await settle();
    doc.getElementById('btn-history').click();
    await settle();
    assert.match(body.textContent, /This program keeps its own history/);
    assert.equal(body.querySelector('.history-open-chat'), null);
    doc.getElementById('btn-history-close').click();

    // Session with recorded lines and alternateOn true -> still renders those lines.
    doc.querySelector('#srail-list .sitem[data-session-id="ct-lines"]').click();
    await settle();
    await settle();
    doc.getElementById('btn-history').click();
    await settle();
    assert.match(body.textContent, /recorded line one/);
    assert.doesNotMatch(body.textContent, /This program keeps its own history/);
  } finally {
    page.close();
  }
});

// Bug it catches (E1): reopening closed Chat Find with F3/Shift+F3 ran openSearch's initial search
// before stepping, so F3 skipped 1 / 2 to 2 / 2 and Shift+F3 opened the first hit's fold first.
test('reopening closed Chat Find with F3 selects 1 / 2 and Shift+F3 opens only the last hit fold', async () => {
  const events = [
    {
      id: 't1:0',
      kind: 'tool',
      rev: 1,
      tool: 'bash',
      status: 'ok',
      ts: '2026-12-30T05:00:01Z',
      input: { command: 'echo first' },
      output: 'first alpha hit',
    },
    { id: 'a1:0', kind: 'assistant', rev: 1, role: 'assistant', ts: '2026-12-30T05:00:02Z', text: 'separator' },
    {
      id: 't2:0',
      kind: 'tool',
      rev: 1,
      tool: 'bash',
      status: 'ok',
      ts: '2026-12-30T05:00:03Z',
      input: { command: 'echo second' },
      output: 'second alpha hit',
    },
  ];
  const page = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-001&view=chat',
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow()], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      if (String(url).includes('tail=1')) {
        return jsonResp({ source: 'claude', cursor: 'c1', reset: false, hasMore: false, beforeCursor: null, events });
      }
      return jsonResp({ source: 'claude', cursor: 'c1', reset: false, hasMore: false, beforeCursor: null, events: [] });
    },
  });
  try {
    const { w, doc } = page;
    await settle();
    await settle();
    const pane = doc.querySelector('.pane[data-session-id="ct-001"]');
    const stream = pane.querySelector('.chat-stream');
    const findBar = doc.getElementById('find-bar');
    const findInput = doc.getElementById('find-input');
    const findStatus = doc.getElementById('find-status');
    const btnFind = doc.getElementById('btn-find');

    // Focus target inside .pane-chat so F3/Shift+F3 shortcut handler activates.
    const focusTarget = pane.querySelector('.pane-chat textarea') || pane.querySelector('.pane-chat');
    if (!focusTarget.hasAttribute('tabindex') && focusTarget.tagName !== 'TEXTAREA') focusTarget.setAttribute('tabindex', '-1');

    const getStepFolds = () => [...stream.querySelectorAll('details.chat-step')];
    const closeAllFolds = () => {
      for (const el of stream.querySelectorAll('details[open]')) el.open = false;
    };

    // Seed searchQuery via Find, then close Find and collapse all folds.
    btnFind.click();
    findInput.value = 'alpha';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(findStatus.textContent, '1 / 2');
    findInput.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    assert.equal(findBar.hidden, true);
    closeAllFolds();
    assert.equal(getStepFolds()[0].open, false);
    assert.equal(getStepFolds()[1].open, false);

    // Reopen with F3 -> selects 1 / 2 (first hit) and opens only the first fold.
    focusTarget.focus();
    focusTarget.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'F3', bubbles: true, cancelable: true }));
    assert.equal(findBar.hidden, false);
    assert.equal(findStatus.textContent, '1 / 2');
    assert.ok(stream.querySelectorAll('mark.chat-find-hit')[0].classList.contains('is-active'));
    assert.equal(getStepFolds()[0].open, true);
    assert.equal(getStepFolds()[1].open, false);

    // Close Find, collapse folds, reopen with Shift+F3 -> selects 2 / 2 and opens only the second fold.
    findInput.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    closeAllFolds();
    focusTarget.focus();
    focusTarget.dispatchEvent(new w.KeyboardEvent('keydown', { key: 'F3', shiftKey: true, bubbles: true, cancelable: true }));
    assert.equal(findBar.hidden, false);
    assert.equal(findStatus.textContent, '2 / 2');
    assert.ok(stream.querySelectorAll('mark.chat-find-hit')[1].classList.contains('is-active'));
    assert.equal(getStepFolds()[0].open, false, 'Shift+F3 must not open the first hit fold before selecting last');
    assert.equal(getStepFolds()[1].open, true);
  } finally {
    page.close();
  }
});

// Bug it catches (E2): renderChat() returned before calling actions.onChatRender(entry) when
// chat.events became empty, leaving stale Find match count and Search older messages button.
test('empty transcript reset clears stale Chat Find status and hides Search older messages', async () => {
  let timers;
  let pollCount = 0;
  const page = await bootTerminalPage({
    width: 1280,
    url: 'http://127.0.0.1:8787/terminal?session=ct-001&view=chat',
    setup: (w) => { timers = installFakeTimers(w); },
    fetchHandler: (url) => {
      if (url === '/api/terms') {
        return jsonResp({ mode: 'local', enrolled: true, unlocked: true, sessions: [sessionRow()], targets: [], foremen: [] });
      }
      if (url === '/api/terms/ticket') return jsonResp({ ticket: 'tk-1' });
      const u = String(url);
      if (u.includes('tail=1')) {
        return jsonResp({
          source: 'claude',
          cursor: 'c1',
          reset: false,
          hasMore: true,
          beforeCursor: 'bc-1',
          events: [
            { id: 'e1:0', kind: 'user', rev: 1, role: 'user', ts: '2026-12-30T05:00:00Z', text: 'first alpha' },
            { id: 'e2:0', kind: 'assistant', rev: 1, role: 'assistant', ts: '2026-12-30T05:00:01Z', text: 'second alpha' },
          ],
        });
      }
      if (u.includes('cursor=c1')) {
        pollCount += 1;
        return jsonResp({ source: 'claude', cursor: 'c2', reset: true, hasMore: false, beforeCursor: null, events: [] });
      }
      return jsonResp({ source: 'claude', cursor: 'c2', reset: false, hasMore: false, beforeCursor: null, events: [] });
    },
  });
  try {
    const { w, doc } = page;
    await settle();
    await settle();
    const findInput = doc.getElementById('find-input');
    const findStatus = doc.getElementById('find-status');
    const btnOlder = doc.getElementById('btn-find-older');

    doc.getElementById('btn-find').click();
    findInput.value = 'alpha';
    findInput.dispatchEvent(new w.Event('input'));
    assert.equal(findStatus.textContent, '1 / 2');
    assert.equal(btnOlder.hidden, false);
    assert.equal(btnOlder.disabled, false);

    // Trigger poll returning empty reset with hasMore: false.
    timers.flush(5000);
    await settle();
    await settle();
    assert.equal(pollCount, 1);
    assert.equal(findStatus.textContent, 'No matches');
    assert.equal(btnOlder.hidden, true);
    assert.equal(btnOlder.disabled, true);
    assert.equal(doc.querySelectorAll('mark.chat-find-hit').length, 0);
  } finally {
    page.close();
  }
});
