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
