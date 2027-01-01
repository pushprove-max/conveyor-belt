// SPDX-License-Identifier: Apache-2.0
// End-to-end jsdom driver paired with dashboard-handlers-term-chain.test.py.
// Loads the real /terminal HTML from the live loopback TLS Board server and evaluates
// the real terminal scripts, bridging fetch() and WebSocket to the server via stdin/stdout JSON lines.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { JSDOM } from 'jsdom';
import { installNotifyStub, read, settle } from './dashboard-view.helpers.mjs';
import { setViewportWidth } from './dashboard-view.terminal-helpers.mjs';

const scenario = process.argv[2];
const rl = createInterface({ input: process.stdin });
let nextRpcId = 1;
let nextConnId = 1;
const pending = new Map();
const wsByConn = new Map();

function rpc(op, fields = {}) {
  const id = nextRpcId++;
  return new Promise((resolve, reject) => {
    pending.set(id, { resolve, reject });
    process.stdout.write(`${JSON.stringify({ id, op, ...fields })}\n`);
  });
}

function makeFakeResp(reply) {
  const headers = reply.headers || {};
  return {
    ok: reply.status >= 200 && reply.status < 300,
    status: reply.status,
    headers: {
      get(name) {
        const key = String(name).toLowerCase();
        for (const [k, v] of Object.entries(headers)) {
          if (k.toLowerCase() === key) return v;
        }
        return null;
      },
    },
    text: async () => reply.body,
    json: async () => JSON.parse(reply.body),
  };
}

function makeBridgeWsClass(sockets, wsFactoryLog) {
  return class BridgeWebSocket extends EventTarget {
    constructor(url, protocols) {
      super();
      this.url = url;
      this.protocols = Array.isArray(protocols) ? protocols : (protocols ? [protocols] : []);
      this.binaryType = 'arraybuffer';
      this.readyState = 0;
      this.protocol = '';
      this.sent = [];
      this.connId = nextConnId++;
      sockets.push(this);
      wsByConn.set(this.connId, this);
      wsFactoryLog.push({ connId: this.connId, url, protocols: [...this.protocols] });
      rpc('ws_open', { connId: this.connId, url, protocols: this.protocols })
        .then((res) => {
          if (this.readyState === 3) return;
          if (res.status === 101) {
            this.readyState = 1;
            this.protocol = res.protocol || '';
            this.dispatchEvent(new Event('open'));
          } else {
            this.readyState = 3;
            wsByConn.delete(this.connId);
            this.dispatchEvent(new Event('error'));
            const ev = new Event('close');
            ev.code = 1006;
            ev.reason = `handshake failed (${res.status})`;
            this.dispatchEvent(ev);
          }
        })
        .catch(() => {
          if (this.readyState === 3) return;
          this.readyState = 3;
          wsByConn.delete(this.connId);
          this.dispatchEvent(new Event('error'));
        });
    }
    send(data) {
      this.sent.push(data);
      if (this.readyState !== 1) return;
      if (typeof data === 'string') {
        void rpc('ws_send', { connId: this.connId, kind: 'text', data });
      } else {
        const bytes = ArrayBuffer.isView(data)
          ? Buffer.from(data.buffer, data.byteOffset, data.byteLength)
          : Buffer.from(data);
        void rpc('ws_send', { connId: this.connId, kind: 'binary', data: bytes.toString('base64') });
      }
    }
    close(code = 1000, reason = '') {
      if (this.readyState === 3) return;
      this.readyState = 3;
      wsByConn.delete(this.connId);
      void rpc('ws_close', { connId: this.connId, code, reason });
      const ev = new Event('close');
      ev.code = code;
      ev.reason = reason;
      this.dispatchEvent(ev);
    }
    _fromServer(msg) {
      if (msg.type === 'binary') {
        const buf = Buffer.from(msg.b64, 'base64');
        const ab = buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength);
        this.dispatchEvent(new MessageEvent('message', { data: ab }));
      } else if (msg.type === 'text') {
        this.dispatchEvent(new MessageEvent('message', { data: msg.data }));
      } else if (msg.type === 'close') {
        if (this.readyState === 3) return;
        this.readyState = 3;
        wsByConn.delete(this.connId);
        const ev = new Event('close');
        ev.code = msg.code ?? 1000;
        ev.reason = msg.reason ?? '';
        this.dispatchEvent(ev);
      } else if (msg.type === 'error') {
        this.dispatchEvent(new Event('error'));
      }
    }
  };
}

function makeXtermCoreFake(doc, adapters) {
  class FakeFitAddon {
    activate() {}
    proposeDimensions() { return { cols: 100, rows: 30 }; }
    dispose() {}
  }

  class FakeWebLinksAddon {
    activate() {}
    dispose() {}
  }

  class FakeTerminal {
    constructor(opts) {
      this.opts = opts;
      this.decoder = new TextDecoder('utf-8', { fatal: false });
      this.dataListeners = new Set();
      this.userInputListeners = new Set();
      this.titleListeners = new Set();
      this._core = {
        coreService: {
          onUserInput: (cb) => {
            this.userInputListeners.add(cb);
            return { dispose: () => { this.userInputListeners.delete(cb); } };
          },
        },
      };
      this.waiters = [];
      this.rec = {
        textarea: null,
        el: null,
        output: '',
        writes: [],
        disposed: false,
        dims: { cols: opts.cols, rows: opts.rows },
        hasDataListener: () => this.dataListeners.size > 0,
        emitInput: (data) => {
          for (const cb of this.userInputListeners) cb(data);
          for (const cb of this.dataListeners) cb(data);
        },
        waitForOutput: (needle, timeoutMs = 8000) => {
          if (this.rec.output.includes(needle)) return Promise.resolve(this.rec.output);
          return new Promise((resolve, reject) => {
            const entry = { needle, resolve, timer: null };
            entry.timer = setTimeout(() => {
              const idx = this.waiters.indexOf(entry);
              if (idx >= 0) this.waiters.splice(idx, 1);
              reject(new Error(`timed out waiting for ${JSON.stringify(needle)} in output (got ${JSON.stringify(this.rec.output.slice(-400))})`));
            }, timeoutMs);
            this.waiters.push(entry);
          });
        },
      };
      adapters.push(this.rec);
    }
    open(el) {
      this.rec.el = el;
      this.textarea = doc.createElement('textarea');
      this.rec.textarea = this.textarea;
      el.appendChild(this.textarea);
    }
    onData(cb) {
      this.dataListeners.add(cb);
      return { dispose: () => this.dataListeners.delete(cb) };
    }
    onTitleChange(cb) {
      this.titleListeners.add(cb);
      return { dispose: () => this.titleListeners.delete(cb) };
    }
    write(chunk, cb) {
      const text = this.decoder.decode(chunk, { stream: true });
      this.rec.writes.push(text);
      this.rec.output += text;
      for (let i = this.waiters.length - 1; i >= 0; i -= 1) {
        if (this.rec.output.includes(this.waiters[i].needle)) {
          const waiter = this.waiters.splice(i, 1)[0];
          clearTimeout(waiter.timer);
          waiter.resolve(this.rec.output);
        }
      }
      if (typeof cb === 'function') cb();
    }
    resize(cols, rows) { this.rec.dims = { cols, rows }; }
    paste(text) { this.rec.emitInput(text); }
    loadAddon(addon) { addon.activate(this); }
    dispose() {
      this.rec.disposed = true;
      for (const waiter of this.waiters.splice(0)) {
        clearTimeout(waiter.timer);
        waiter.reject(new Error('terminal disposed'));
      }
    }
  }

  return { Terminal: FakeTerminal, FitAddon: FakeFitAddon, WebLinksAddon: FakeWebLinksAddon };
}

function waitForCondition(checkFn, label, timeoutMs = 6000) {
  const deadline = Date.now() + timeoutMs;
  return new Promise((resolve, reject) => {
    const tick = () => {
      if (checkFn()) { resolve(); return; }
      if (Date.now() >= deadline) { reject(new Error(`timed out waiting for ${label}`)); return; }
      setImmediate(tick);
    };
    tick();
  });
}

rl.on('line', (line) => {
  if (!line.trim()) return;
  const msg = JSON.parse(line);
  if (msg.event === 'ws') {
    const sock = wsByConn.get(msg.connId);
    if (sock) sock._fromServer(msg);
    return;
  }
  const slot = pending.get(msg.id);
  if (!slot) return;
  pending.delete(msg.id);
  if (msg.ok) slot.resolve(msg);
  else slot.reject(new Error(msg.error || 'rpc error'));
});

async function bootRealTerminal(origin, width = 1280) {
  const pageResp = await rpc('http', { method: 'GET', url: '/terminal' });
  assert.equal(pageResp.status, 200, 'GET /terminal must return 200 for signed-in user');
  assert.equal(pageResp.headers['content-security-policy'], "frame-ancestors 'self'");
  assert.doesNotMatch(pageResp.body, /<meta\b[^>]*http-equiv\s*=\s*["']?Content-Security-Policy/i);

  const dom = new JSDOM(pageResp.body, { url: `${origin}/terminal`, runScripts: 'outside-only' });
  const w = dom.window;
  setViewportWidth(w, width);
  const calls = [];
  const sockets = [];
  const wsFactoryLog = [];
  const adapters = [];
  const focusLog = [];
  const eventSources = [];

  w.fetch = async (target, opts) => {
    const method = (opts && opts.method) || 'GET';
    const body = opts && opts.body !== undefined ? String(opts.body) : null;
    const headers = opts && opts.headers ? { ...opts.headers } : {};
    calls.push({ url: target, method, body });
    const reply = await rpc('http', { method, url: target, body, headers });
    return makeFakeResp(reply);
  };
  w.WebSocket = makeBridgeWsClass(sockets, wsFactoryLog);
  w.EventSource = class SpyEventSource {
    constructor(url) {
      this.url = url;
      eventSources.push(this);
    }
    close() {}
  };
  w.ResizeObserver = class NoopResizeObserver {
    observe() {}
    disconnect() {}
  };

  w.eval(read('focus.js'));
  w.eval(read('app-shared.js'));
  const origQuiet = w.DASH_FOCUS.focusQuiet;
  w.DASH_FOCUS = Object.freeze({
    focusQuiet(el) { focusLog.push(el); origQuiet(el); },
    focusInto(el) { focusLog.push(el); origQuiet(el); },
  });
  // Load the real parts/ct-term-*.js helpers and parts/ct-term.js adapter and fake only the xterm.js core constructors.
  w.eval(read('parts/ct-term-osc52.js'));
  w.eval(read('parts/ct-term-search.js'));
  w.eval(read('parts/ct-term-status.js'));
  w.eval(read('parts/ct-notify-rules.js'));
  w.eval(read('parts/ct-push.js'));
  w.eval(read('terminal-touchselect.js'));
  w.eval(read('parts/ct-term-links.js'));
  w.eval(read('parts/ct-term-prefs.js'));
  w.eval(read('parts/ct-term-webgl.js'));
  w.eval(read('parts/ct-term-queue.js'));
  w.eval(read('parts/ct-term.js'));
  const realCT = w.CT_TERM;
  const fakeCore = makeXtermCoreFake(w.document, adapters);
  w.CT_TERM = Object.freeze({
    ...realCT,
    createTermAdapter: (deps) => realCT.createTermAdapter({ ...deps, ...fakeCore }),
  });
  for (const name of ['parts/voice-mic-rules.js', 'parts/voice-mic.js', 'terminal-state.js', 'terminal-ws.js', 'terminal-upload.js', 'terminal-paste.js', 'terminal-pastebox.js', 'terminal-find.js', 'terminal-touchbar.js', 'terminal-history.js', 'terminal-ui.js', 'terminal-rail.js', 'terminal-status.js', 'terminal-chrome.js', 'terminal-display.js', 'terminal-context.js', 'terminal-research-setup.js', 'terminal-takeover.js', 'terminal-modals.js', 'terminal-pulse.js', 'terminal-page.js', 'terminal-split.js', 'terminal-exited.js', 'terminal-viewport.js', 'terminal-panes.js', 'terminal-pickers.js', 'terminal-history-search.js', 'terminal-handoff.js', 'panels/index.js', 'parts/belt-rules.js', 'parts/ct-shell-rules.js', 'terminal-chat-time.js', 'terminal-chat-run.js', 'terminal-chat-plan.js','terminal-chat-draw.js', 'terminal-chat-md.js', 'terminal-chat-prompt.js', 'terminal-chat-pending.js', 'terminal-chat-input.js', 'terminal-chat-composer.js', 'terminal-chat-lightbox.js', 'terminal-chat-status.js', 'terminal-chat-mode.js', 'terminal-chat-sends.js', 'terminal-chat.js', 'terminal-browser-input.js', 'terminal-browser-annot.js', 'terminal-browser-touch.js', 'terminal-browser.js', 'parts/needs-actions.js', 'terminal-alert.js', 'terminal.js']) {
    w.eval(read(name));
  }
  await waitForCondition(
    () => calls.some((c) => c.method === 'GET' && c.url === '/api/terms')
      && w.document.getElementById('empty-text').textContent !== 'Checking terminal status…',
    'initial /api/terms load',
  );
  await settle();
  return { w, doc: w.document, calls, sockets, wsFactoryLog, adapters, focusLog, eventSources, close: () => w.close() };
}

async function openFirstTab(page, sessionId) {
  await waitForCondition(
    () => page.doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`) !== null,
    `session ${sessionId} in rail`,
  );
  const item = page.doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`);
  assert.ok(item, `session ${sessionId} missing from rail`);
  item.click();
  await waitForCondition(
    () => page.sockets.length >= 1 && page.sockets.at(-1).readyState === 1
      && page.adapters.length >= 1 && page.adapters.at(-1).hasDataListener(),
    'websocket open',
  );
  await settle();
  return { ws: page.sockets.at(-1), adapter: page.adapters.at(-1) };
}

async function run() {
  const init = await rpc('init');
  const { origin, password, sessionId } = init;
  const page = await bootRealTerminal(origin);
  try {
    const { doc, calls, sockets, wsFactoryLog, adapters, focusLog, eventSources } = page;

    if (scenario === 'rail_wait') {
      const row = doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`);
      assert.ok(row.querySelector('.dot-waiting'));
      assert.match(row.querySelector('.sitem-sub').textContent, / · Waiting for input$/);
      return;
    }

    if (scenario === 'board_wait') {
      const { v2 } = await import('./dashboard-view.ct2-helpers.mjs');
      const notify = { enabled: true, events: { terminal: true } };
      const board = v2({ tab: 'overview', store: { 'conveyor-board-layout-2': JSON.stringify({ notify }) } });
      try {
        const stub = installNotifyStub(board, 'granted');
        await settle();
        // Exercise both authenticated routes without waiting for the server's four-second activity cache.
        for (const url of ['/api/terms', '/api/terms?state=1']) {
          if (url.includes('?')) await rpc('wait_for_input');
          const response = await page.w.fetch(url);
          assert.equal(response.status, 200);
          board.termsReply = response;
          board.dispatchEvent(new board.Event('focus'));
          await settle();
        }
        assert.equal(board.document.querySelector('#nav-terminal .warn').textContent, '1 waiting');
        assert.match(board.document.title, /1 waiting/);
        assert.equal(stub.created.length, 1);
        assert.match(stub.created[0].opts.body, /sample shell/);
      } finally { board.close(); }
      return;
    }

    if (scenario === 'capability_unlock_and_sessions') {
      // Local mode reuses the Board session directly: no unlock prompt, live tmux session shown immediately.
      await waitForCondition(() => doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`) !== null, 'session in rail');
      assert.equal(doc.getElementById('btn-lock-toggle').hidden, true);
      assert.equal(doc.getElementById('btn-empty-unlock').hidden, true);
      assert.equal(doc.getElementById('sbar-lock').textContent, 'Board session');
      assert.equal(calls.some((c) => c.method === 'POST' && c.url === '/api/terms/unlock'), false);
      assert.ok(doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`), 'local rail shows live tmux session');

      // Opening the session from the rail renders its tab in #tab-list.
      doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`).click();
      await waitForCondition(() => doc.querySelector(`#tab-list [data-session-id="${sessionId}"]`) !== null, 'session tab');
      assert.ok(doc.querySelector(`#tab-list [data-session-id="${sessionId}"]`));
      return;
    }

    if (scenario === 'websocket_stream_into_xterm') {
      const { ws, adapter } = await openFirstTab(page, sessionId);
      assert.equal(wsFactoryLog.length, 1);
      assert.equal(wsFactoryLog[0].protocols[0], 'conveyor-term-v1');
      assert.match(wsFactoryLog[0].protocols[1], /^conveyor-ticket-[A-Za-z0-9_-]+$/);
      assert.equal(ws.protocol, 'conveyor-term-v1', 'server must echo only conveyor-term-v1, never the ticket');

      // Use a split expression so the PTY input echo never contains the expected token.
      adapter.emitInput('echo "CHAIN_"$(echo "OK_42")\r');
      await adapter.waitForOutput('CHAIN_OK_42');
      assert.ok(ws.sent.some((m) => typeof m === 'string' && JSON.parse(m).type === 'userInput'));
      await waitForCondition(() => ws.sent.some((m) => typeof m === 'string' && JSON.parse(m).type === 'ack'), 'batched ack');
      return;
    }

    if (scenario === 'history_snapshot_and_alternate_on') {
      const { adapter } = await openFirstTab(page, sessionId);
      // Scroll lines off the top of the pane so tmux history_size > 0 for capture-pane -E -1.
      adapter.emitInput('printf "HIST_%s_42\\n" "PLAIN"; seq 1 45; echo "SCROLL_"$(echo "DONE")\r');
      await adapter.waitForOutput('SCROLL_DONE');

      doc.getElementById('btn-history').click();
      await waitForCondition(() => !doc.getElementById('history-ov').hidden && doc.getElementById('history-body').textContent.includes('HIST_PLAIN_42'), 'plain history');
      assert.equal(doc.getElementById('history-note').open, false, 'alternate-screen notice must stay closed for normal screen');
      assert.ok(calls.some((c) => c.method === 'GET' && c.url.startsWith(`/api/terms/${sessionId}/history?lines=2000`)));
      doc.getElementById('btn-history-close').click();
      await settle();

      adapter.emitInput('printf "\\033[?1049h\\033[2JALT_%s_77\\r\\n" "SCREEN"\r');
      await adapter.waitForOutput('ALT_SCREEN_77');
      doc.getElementById('btn-history').click();
      await waitForCondition(() => !doc.getElementById('history-ov').hidden && doc.getElementById('history-note').open === true, 'alternate_on history');
      assert.match(doc.getElementById('history-note-body').textContent, /alternate screen/i);
      doc.getElementById('btn-history-close').click();
      adapter.emitInput('printf "\\033[?1049l"\r');
      await settle();
      return;
    }

    if (scenario === 'multi_window_concurrent_attach') {
      const { adapter } = await openFirstTab(page, sessionId);
      assert.equal(doc.getElementById('banner-takeover'), null);
      assert.equal(doc.getElementById('btn-take-control'), null);
      adapter.emitInput('echo "OWNER_"$(echo "ONE")\r');
      await adapter.waitForOutput('OWNER_ONE');

      // Second window receives a 200 ticket and attaches concurrently without disconnecting the first.
      const second = await rpc('second_ticket', { sessionId });
      assert.equal(second.status, 200);
      const secondTicket = JSON.parse(second.body).ticket;
      const ws2 = await rpc('ws_open', {
        connId: 99,
        url: `${page.w.location.origin.replace(/^https:/, 'wss:')}/ws/term/${encodeURIComponent(sessionId)}`,
        protocols: ['conveyor-term-v1', `conveyor-ticket-${secondTicket}`],
      });
      assert.equal(ws2.status, 101);
      await rpc('ws_send', { connId: 99, kind: 'text', data: JSON.stringify({ type: 'userInput', data: 'echo "WIN_"$(echo "TWO")\r' }) });
      await adapter.waitForOutput('WIN_TWO');
      assert.equal(sockets[0].readyState, 1, 'first window must stay open when second window attaches');
      assert.equal(doc.getElementById('banner-disc').hidden, true);

      // Closing the second window leaves the first window live and writable.
      await rpc('ws_close', { connId: 99, code: 1000, reason: '' });
      await settle();
      assert.equal(sockets[0].readyState, 1, 'first window must stay open when second window closes');
      adapter.emitInput('echo "STILL_"$(echo "OPEN")\r');
      await adapter.waitForOutput('STILL_OPEN');
      return;
    }

    if (scenario === 'pulse_dock_alongside_live_terminal') {
      const { adapter } = await openFirstTab(page, sessionId);
      const btnPulse = doc.getElementById('btn-pulse');
      const pulsePane = doc.getElementById('pulse-pane');
      assert.equal(pulsePane.hidden, true);
      assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
      assert.equal(calls.filter((c) => c.url === '/me').length, 0);
      assert.equal(eventSources.length, 0);

      btnPulse.click();
      await waitForCondition(() => !pulsePane.hidden && doc.querySelector('#pulse-frame-host iframe') !== null, 'pulse iframe mounted');
      await settle();
      const iframe = doc.querySelector('#pulse-frame-host iframe');
      assert.equal(iframe.getAttribute('src'), '/pulse');
      assert.equal(iframe.hasAttribute('sandbox'), false, 'Pulse iframe must be unsandboxed on same origin');
      assert.equal(calls.filter((c) => c.url === '/me').length, 1);
      assert.equal(eventSources.length, 0, '/terminal must not open a second /events EventSource');

      // Verify the iframe src resolves cleanly on the real server.
      const pulseResp = await rpc('http', { method: 'GET', url: iframe.getAttribute('src') });
      assert.equal(pulseResp.status, 200);
      assert.match(pulseResp.body, /pulse/i);

      // Live terminal I/O continues uninterrupted while the Pulse dock is open.
      adapter.emitInput('echo "PULSE_LIVE_"$(echo "IO_99")\r');
      await adapter.waitForOutput('PULSE_LIVE_IO_99');

      // Scope toggle remounts the iframe pointing to /pulse?project=sample and still resolves on the real server.
      doc.getElementById('btn-pulse-repo').click();
      await waitForCondition(() => {
        const cur = doc.querySelector('#pulse-frame-host iframe');
        return cur && cur.getAttribute('src') === '/pulse?project=sample';
      }, 'repo-scoped pulse iframe');
      const repoIframe = doc.querySelector('#pulse-frame-host iframe');
      assert.equal(repoIframe.getAttribute('src'), '/pulse?project=sample');
      const repoPulseResp = await rpc('http', { method: 'GET', url: repoIframe.getAttribute('src') });
      assert.equal(repoPulseResp.status, 200);
      adapter.emitInput('echo "PULSE_SCOPE_"$(echo "OK_88")\r');
      await adapter.waitForOutput('PULSE_SCOPE_OK_88');

      // Closing Pulse unmounts the iframe and restores terminal focus.
      const focusBefore = focusLog.length;
      doc.getElementById('btn-pulse-close').click();
      await settle();
      assert.equal(pulsePane.hidden, true);
      assert.equal(doc.querySelector('#pulse-frame-host iframe'), null);
      assert.equal(focusLog.length, focusBefore + 1);
      assert.equal(focusLog.at(-1), adapter.textarea);
      assert.equal(eventSources.length, 0);
      return;
    }

    throw new Error(`unknown scenario: ${scenario}`);
  } finally {
    for (const sock of page.sockets) {
      if (sock.readyState === 1) sock.close();
    }
    page.close();
    rl.close();
  }
}

run().catch((err) => {
  process.stderr.write(`${err.stack || err.message}\n`);
  process.exit(1);
});
