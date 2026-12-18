// SPDX-License-Identifier: Apache-2.0
// End-to-end jsdom driver paired with dashboard-handlers-term-chain.test.py.
// Loads the real /terminal HTML from the live loopback TLS Board server and evaluates
// the real terminal scripts, bridging fetch() and WebSocket to the server via stdin/stdout JSON lines.
import assert from 'node:assert/strict';
import { createInterface } from 'node:readline';
import { JSDOM } from 'jsdom';
import { read, settle } from './dashboard-view.helpers.mjs';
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

function makeGhosttyCoreFake(doc, adapters, loadCalls) {
  const ghostty = { memory: { buffer: new ArrayBuffer(19 * 64 * 1024) } };

  class FakeFitAddon {
    activate() {}
    proposeDimensions() { return { cols: 100, rows: 30 }; }
    dispose() {}
  }

  class FakeTerminal {
    constructor(opts) {
      this.opts = opts;
      this.decoder = new TextDecoder('utf-8', { fatal: false });
      this.dataListeners = new Set();
      this.waiters = [];
      this.rec = {
        textarea: null,
        el: null,
        output: '',
        writes: [],
        disposed: false,
        dims: { cols: opts.cols, rows: opts.rows },
        hasDataListener: () => this.dataListeners.size > 0,
        emitInput: (data) => { for (const cb of this.dataListeners) cb(data); },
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

  return async () => ({
    Ghostty: { load: async (wasmUrl) => { loadCalls.push(wasmUrl); return ghostty; } },
    Terminal: FakeTerminal,
    FitAddon: FakeFitAddon,
  });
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
  assert.equal(pageResp.headers['content-security-policy'], "frame-ancestors 'none'");
  assert.match(pageResp.body, /script-src 'self' 'wasm-unsafe-eval'/);

  const dom = new JSDOM(pageResp.body, { url: `${origin}/terminal`, runScripts: 'outside-only' });
  const w = dom.window;
  setViewportWidth(w, width);
  const calls = [];
  const sockets = [];
  const wsFactoryLog = [];
  const adapters = [];
  const loadCalls = [];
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
  const origQuiet = w.DASH_FOCUS.focusQuiet;
  w.DASH_FOCUS = Object.freeze({
    focusQuiet(el) { focusLog.push(el); origQuiet(el); },
    focusInto(el) { focusLog.push(el); origQuiet(el); },
  });
  // Load the real parts/ct-term.js adapter and fake only the ghostty-web module core.
  w.eval(read('parts/ct-term.js'));
  const realCT = w.CT_TERM;
  const importModule = makeGhosttyCoreFake(w.document, adapters, loadCalls);
  w.CT_TERM = Object.freeze({
    ...realCT,
    createTermAdapter: (deps) => realCT.createTermAdapter({ ...deps, importModule }),
  });
  for (const name of ['terminal-ui.js', 'terminal-chrome.js', 'terminal-modals.js', 'terminal-pulse.js', 'terminal.js']) {
    w.eval(read(name));
  }
  await waitForCondition(
    () => calls.some((c) => c.method === 'GET' && c.url === '/api/terms')
      && w.document.getElementById('empty-text').textContent !== 'Checking terminal status…',
    'initial /api/terms load',
  );
  await settle();
  return { w, doc: w.document, calls, sockets, wsFactoryLog, adapters, loadCalls, focusLog, eventSources, close: () => w.close() };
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
    const { doc, calls, sockets, wsFactoryLog, adapters, loadCalls, focusLog, eventSources } = page;

    if (scenario === 'capability_unlock_and_sessions') {
      // Locked capability response must keep rail empty and prompt to unlock.
      assert.equal(doc.getElementById('btn-lock-toggle').textContent, 'Unlock');
      assert.equal(doc.querySelectorAll('#srail-list .sitem').length, 0);
      assert.equal(doc.getElementById('btn-empty-unlock').hidden, false);

      doc.getElementById('btn-empty-unlock').click();
      await settle();
      doc.getElementById('unlock-password').value = password;
      doc.getElementById('form-unlock').dispatchEvent(new page.w.Event('submit', { bubbles: true, cancelable: true }));
      await waitForCondition(() => doc.getElementById('btn-lock-toggle').textContent === 'Lock', 'unlock state');
      await waitForCondition(() => doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`) !== null, 'session in rail');
      await settle();

      assert.ok(calls.some((c) => c.method === 'POST' && c.url === '/api/terms/unlock'));
      assert.ok(calls.filter((c) => c.method === 'GET' && c.url === '/api/terms').length >= 2);
      assert.equal(doc.getElementById('btn-lock-toggle').textContent, 'Lock');
      assert.ok(doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`), 'unlocked rail shows live tmux session');

      // Opening the session from the rail renders its tab in #tab-list.
      doc.querySelector(`#srail-list .sitem[data-session-id="${sessionId}"]`).click();
      await waitForCondition(() => doc.querySelector(`#tab-list [data-session-id="${sessionId}"]`) !== null, 'session tab');
      assert.ok(doc.querySelector(`#tab-list [data-session-id="${sessionId}"]`));
      return;
    }

    if (scenario === 'websocket_stream_into_ghostty') {
      const { ws, adapter } = await openFirstTab(page, sessionId);
      assert.equal(wsFactoryLog.length, 1);
      assert.equal(wsFactoryLog[0].protocols[0], 'conveyor-term-v1');
      assert.match(wsFactoryLog[0].protocols[1], /^conveyor-ticket-[A-Za-z0-9_-]+$/);
      assert.equal(ws.protocol, 'conveyor-term-v1', 'server must echo only conveyor-term-v1, never the ticket');

      assert.deepEqual(loadCalls, ['/vendor/ghostty/ghostty-vt.wasm']);
      // Use a split expression so the PTY input echo never contains the expected token.
      adapter.emitInput('echo "CHAIN_"$(echo "OK_42")\r');
      await adapter.waitForOutput('CHAIN_OK_42');
      assert.ok(ws.sent.some((m) => typeof m === 'string' && JSON.parse(m).type === 'userInput'));
      assert.ok(ws.sent.some((m) => typeof m === 'string' && JSON.parse(m).type === 'ack'));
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

    if (scenario === 'attachment_ownership_and_takeover') {
      const { adapter } = await openFirstTab(page, sessionId);
      adapter.emitInput('echo "OWNER_"$(echo "ONE")\r');
      await adapter.waitForOutput('OWNER_ONE');

      // Second window without takeover must receive 409 already_attached.
      const refused = await rpc('second_ticket', { sessionId, takeover: false });
      assert.equal(refused.status, 409);
      assert.equal(JSON.parse(refused.body).code, 'already_attached');
      assert.equal(doc.getElementById('banner-takeover').hidden, true);

      // Second window with takeover displaces the first WebSocket and displays Take control banner.
      const taken = await rpc('second_ticket', { sessionId, takeover: true });
      assert.equal(taken.status, 200);
      await waitForCondition(() => !doc.getElementById('banner-takeover').hidden, 'takeover banner');
      assert.equal(doc.getElementById('banner-disc').hidden, true, 'takeover must not show generic disconnected banner');
      assert.equal(doc.getElementById('btn-take-control').textContent, 'Take control');

      // Clicking Take control calls POST /api/terms/ticket with takeover:true and reconnects cleanly.
      const prevWsCount = sockets.length;
      doc.getElementById('btn-take-control').click();
      await waitForCondition(() => sockets.length > prevWsCount && sockets.at(-1).readyState === 1, 'reattach after take control');
      await settle();
      assert.equal(doc.getElementById('banner-takeover').hidden, true);
      const ticketCall = calls.filter((c) => c.method === 'POST' && c.url === '/api/terms/ticket').at(-1);
      assert.equal(JSON.parse(ticketCall.body).takeover, true);
      adapter.emitInput('echo "OWNER_"$(echo "BACK")\r');
      await adapter.waitForOutput('OWNER_BACK');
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

      // Closing Pulse unmounts the iframe and restores Ghostty focus.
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
