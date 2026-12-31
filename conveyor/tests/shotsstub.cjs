#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
const http = require('http'); const crypto = require('crypto'); const fs = require('fs');
const log = (o) => fs.appendFileSync(process.env.STUB_LOG, JSON.stringify(o) + '\n');
const refused = process.env.STUB_FAIL || ''; const fetchOn = new Map(); const widthOf = new Map(); let n = 0;
// As the browser does, a request pauses only when a urlPattern of Fetch.enable matches it (* any text, ? one
// character, \ escapes); no patterns pause every request.
const glob = (p) => new RegExp(`^${p.replace(/\\(.)|([*?])|([^\\*?]+)/g, (_, e, w, t) => (w ? (w === '*' ? '.*' : '.') : (e ?? t).replace(/[.*+?^${}()|[\]\\\/]/g, '\\$&')))}$`);
const pauses = (s, url) => { const ps = fetchOn.get(s); return !ps || ps.some((p) => glob(p.urlPattern ?? '*').test(url)); };
const srv = http.createServer();
srv.on('upgrade', (req, sock) => {
  const key = crypto.createHash('sha1').update(req.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
  sock.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${key}\r\n\r\n`);
  const send = (o) => {
    const p = Buffer.from(JSON.stringify(o)); const h = Buffer.alloc(p.length < 126 ? 2 : 4);
    h[0] = 0x81; if (p.length < 126) h[1] = p.length; else { h[1] = 126; h.writeUInt16BE(p.length, 2); }
    sock.write(Buffer.concat([h, p]));
  };
  const urls = new Map(), missing = new Set();
  let ticks = 0;
  const handle = async (m) => {
    const s = m.sessionId; const reply = (result) => send({ id: m.id, result, sessionId: s });
    log({ method: m.method, params: m.params, session: s || '' });
    if (m.method === refused) return send({ id: m.id, error: { code: -32000, message: 'refused by the stub' }, sessionId: s });
    if (m.method === 'Target.createTarget') { n += 1; return reply({ targetId: `t${n}` }); }
    if (m.method === 'Target.attachToTarget') return reply({ sessionId: `s${m.params.targetId}` });
    if (m.method === 'Fetch.enable') { fetchOn.set(s, m.params.patterns); return reply({}); }
    if (m.method === 'Emulation.setDeviceMetricsOverride') { widthOf.set(s, m.params.width); return reply({}); }
    if (m.method === 'Page.getLayoutMetrics') return reply({ cssContentSize: { x: 0, y: 0, width: 100, height: 500 } });
    if (m.method === 'Runtime.evaluate') {
      if (m.params.expression.includes('SHOTS_CLICK')) {
        const iframes = [], pane = { hidden: true }, notice = { hidden: true, innerText: '' }, auth = { hidden: true, innerText: '' };
        const els = { 'pulse-pane': pane, 'pulse-notice': notice, 'pulse-auth': auth };
        let ct = 0;
        const doc = {
          getElementById: (id) => els[id] || null,
          querySelectorAll: (q) => (q === 'iframe' ? iframes : []),
          querySelector: () => ({ click: () => {
            if (refused === 'click-display') return;
            pane.hidden = false;
            if (refused === 'click-script') {
              const u = new URL('/pulse.js', urls.get(s)).href;
              send({ method: 'Network.responseReceived', params: { type: 'Script', response: { url: u, status: 404 } }, sessionId: s });
              iframes.push({ contentDocument: { readyState: 'complete', fonts: {}, querySelector: () => ({ innerText: 'Pulse' }), body: { innerText: 'Pulse' } } });
            }
          } }),
          fonts: {}, documentElement: { scrollHeight: 500 },
        };
        const value = await require('node:vm').runInNewContext(m.params.expression, {
          document: doc, requestAnimationFrame: (cb) => cb(), Date: { now: () => refused === 'click-timeout' ? 11000 * ct : 0 },
          setTimeout: (done) => {
            ct += 1;
            if (refused === 'click-notice') {
              notice.hidden = false; notice.innerText = 'Could not load Pulse (404).';
              send({ method: 'Network.responseReceived', params: { type: 'Fetch', response: { url: new URL('/me', urls.get(s)).href, status: 404 } }, sessionId: s });
            } else if (refused === 'click-auth') {
              auth.hidden = false; auth.innerText = 'Session expired';
              send({ method: 'Network.responseReceived', params: { type: 'Fetch', response: { url: new URL('/me', urls.get(s)).href, status: 401 } }, sessionId: s });
            }
            done();
          },
        });
        log({ clickMode: refused, clickTicks: ct, clickValue: value });
        return reply({ result: { value } });
      }
      const ready = !missing.has(s);
      const thrown = refused === 'render' && widthOf.get(s) === 390;
      const loc = { href: urls.get(s) };
      const termAuto = refused === 'term-auto';
      let termOpen = false;
      const main = { dataset: {}, innerText: thrown ? 'The Board could not draw Tests' : ready ? 'Rows' : 'Reading the tests',
        querySelector: (q) => thrown && (q.includes('[data-state="error"]') || q.includes('[data-draw-error]')) ? {} : null };
      const termFrame = { contentDocument: { readyState: 'complete', getElementById: (id) => id === 'btn-pulse' ? {} : null } };
      const document = { querySelector: () => main, fonts: {}, documentElement: { scrollHeight: 500 },
        getElementById: (id) => (termOpen && id === 'term-view' ? { hidden: false } : termOpen && id === 'term-frame' ? termFrame : null) };
      // DASH arrives before the rows. Only the wait for the drawn marker advances this clock.
      const setTimeout = (done) => {
        if (termAuto) {
          if (!termOpen) { termOpen = true; loc.href = new URL('?tab=terminal&dock=closed', urls.get(s)).href; }
          else ticks += 1;
          log({ waited: true }); done(); return;
        }
        if (!ready) throw Error('wait exceeded 20 s');
        log({ waited: true });
        main.dataset.drawn = refused.startsWith('click-') ? 'terminal/default' : 'tests/' + new URL(urls.get(s)).searchParams.get('view');
        done();
      };
      const value = await require('node:vm').runInNewContext(m.params.expression, {
        window: { DASH: { panels: { tests: { data: { testsRev: 'a' } } } } }, document,
        location: loc, URL, requestAnimationFrame: (cb) => cb(), setTimeout,
        Date: { now: () => ready ? (termAuto ? 21000 * ticks : 0) : 21000 * ticks++ },
      });
      return reply({ result: { value } });
    }
    if (m.method === 'Page.captureScreenshot') return reply({ data: Buffer.from(`png:${widthOf.get(s) ?? ''}`).toString('base64') });
    if (m.method !== 'Page.navigate') return reply({});
    const u = m.params.url;
    urls.set(s, u);
    if (new URL(u).searchParams.get('view') === 'explorer') {
      const width = widthOf.get(s);
      const script = process.env.STUB_FAIL === 'script' && width === 390;
      const repo = refused === 'rows' && width === 390 ? 'absent' : 'sample';
      const url = new URL(script ? '/broken.js' : '/part?repo=' + repo + '&tab=tests', u).href;
      const res = await fetch(url);
      if (!script && (!res.ok || !(await res.json()).panels.tests.data.tests.files.length)) missing.add(s);
      send({ method: 'Network.responseReceived', params: { type: script ? 'Script' : 'Fetch', response: { url, status: res.status } }, sessionId: s });
    }
    if (u.startsWith('http:')) {
      if ((refused === 'published' && new URL(u).pathname === '/index.html')
        || (refused === 'data' && !fetchOn.has(s) && /\.html$/.test(new URL(u).pathname))) {
        log({ data: await (await fetch(new URL('/data.js', u))).text() });
      }
      if (refused === 'api' && !fetchOn.has(s) && /\.html$/.test(new URL(u).pathname)) {
        const ra = await fetch(new URL('/api/terms?state=1', u)), rm = await fetch(new URL('/plan/mockup?source=1', u));
        const rme = await fetch(new URL('/me', u)), rt = await fetch(new URL('/terminal', u)), rp = await fetch(new URL('/pulse', u));
        log({ apiStatus: ra.status, apiBody: await ra.text(), mockupApiStatus: rm.status, meStatus: rme.status, meBody: await rme.text(), termStatus: rt.status, pulseStatus: rp.status });
      }
      if (refused === 'bench' && !fetchOn.has(s) && /\.html$/.test(new URL(u).pathname)) {
        const r0 = await fetch(new URL('/bench', u));
        const rh = await fetch(new URL('/bench?repo=sample', u));
        const hb = await rh.text();
        const hd = rh.status === 200 ? JSON.parse(hb) : { runs: [] };
        const liveId = (hd.runs.find((r) => r.state === 'running') || {}).id || 'none';
        const doneId = (hd.runs.find((r) => r.state === 'done') || {}).id || 'none';
        const rl = await fetch(new URL(`/bench?repo=sample&run=${encodeURIComponent(liveId)}`, u));
        const re = await fetch(new URL(`/bench?repo=sample&run=${encodeURIComponent(doneId)}`, u));
        const rm = await fetch(new URL('/bench?repo=sample&run=missing', u));
        log({ benchNoRepoStatus: r0.status, benchHistStatus: rh.status, benchHistBody: hb,
          benchRunStatus: rl.status, benchRunBody: await rl.text(),
          benchEndedStatus: re.status, benchEndedBody: await re.text(), benchMissStatus: rm.status });
      }
      const r = await fetch(u); log({ fetched: u, status: r.status, csp: r.headers.get('content-security-policy'), body: await r.text() });
      const o = `${new URL(u).origin}/other.html`; const r2 = await fetch(o); log({ fetched: o, status: r2.status });
    }
    reply({ frameId: 'f' });
    if (fetchOn.has(s)) for (const [requestId, url] of [['own', u], ['away', 'https://example.com/x.png']]) if (pauses(s, url)) send({ method: 'Fetch.requestPaused', params: { requestId, request: { url } }, sessionId: s });
    send({ method: 'Page.loadEventFired', params: {}, sessionId: s });
  };
  let buf = Buffer.alloc(0);
  sock.on('error', () => {});
  sock.on('data', (d) => {
    buf = Buffer.concat([buf, d]);
    for (;;) {
      if (buf.length < 2) return;
      let len = buf[1] & 127; let off = 2;
      if (len === 126) { if (buf.length < 4) return; len = buf.readUInt16BE(2); off = 4; } else if (len === 127) { if (buf.length < 10) return; len = Number(buf.readBigUInt64BE(2)); off = 10; }
      if (buf.length < off + 4 + len) return;
      const mask = buf.subarray(off, off + 4); const p = Buffer.from(buf.subarray(off + 4, off + 4 + len)); const op = buf[0] & 15;
      for (let i = 0; i < len; i += 1) p[i] ^= mask[i & 3];
      buf = buf.subarray(off + 4 + len);
      if (op === 1) handle(JSON.parse(p.toString()));
    }
  });
});
srv.listen(0, '127.0.0.1', () => process.stderr.write(`DevTools listening on ws://127.0.0.1:${srv.address().port}/devtools/browser/stub\n`));
