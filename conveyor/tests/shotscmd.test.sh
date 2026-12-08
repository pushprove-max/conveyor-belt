#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh shots <mockup> <page>` (commands/shots.sh), a card's one browser step. No case starts a
# browser (the owner's order of 2026-11-14): a case of the whole command has an empty browsers folder
# (SHOTS_BROWSERS), so a run that passes the command's checks ends 6, "no browser on this host", before any browser
# step; a case of the browser step (shotsbrowse) runs it on a stub DevTools endpoint in place of the browser.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: the installed Board (a page that loads app.js, its data.js beside it, as the Board publishes it in
# the state folder) was refused with no --data as a page that shows no data, though it reads that data.js from disk.
# With no data.js beside it, the page is still refused (exit 2).
t_shotscmdboarddata() {
  local out rc b=$T/$CASE/dashboard
  setup '[]'
  mkdir -p "$b" "$T/$CASE/none" && printf '<p>m</p>\n' > "$T/$CASE/m.html" \
    && printf '<script src="data.js"></script><script src="app.js"></script>\n' > "$b/index.html" \
    && echo 'window.DASH = {"panels": {}};' > "$b/data.js" || fail "the Board's folder"
  out=$(cd "$R" && SHOTS_BROWSERS=$T/$CASE/none loop shots "$T/$CASE/m.html" "$b/index.html?tab=rules" 2>&1); rc=$?
  [ "$rc" = 6 ] && [ "$out" = "shots: no browser on this host" ] \
    || fail "shots on the Board's page with its data.js beside it, no --data, was refused (exit $rc, not 6): $out"
  rm -f "$b/data.js"
  out=$(cd "$R" && SHOTS_BROWSERS=$T/$CASE/none loop shots "$T/$CASE/m.html" "$b/index.html?tab=rules" 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$out" = "shots: $b/index.html is the Board's page, which shows no data with no --data <snapshot.json>; no pictures taken" ] \
    || fail "shots on the Board's page with no data.js and no --data was not refused (exit $rc, not 2): $out"
}

# The browser step (shotsbrowse) run on a stub browser in <case folder>, with <stub's refused method or ''>: a mockup
# with a script payload and an other.html beside it, and the Board's page (it loads app.js) with a snapshot. The stub
# is a DevTools endpoint that logs each call to cdp.log, answers it, fetches each http page asked for (and /other.html
# of its origin) and, in a tab with Fetch on, pauses one request to that page and one to example.com, each only where
# the tab's Fetch patterns match it, as the browser does: a filter of the mockup's origin alone lets the second through
# unseen, and the case fails. A stub, not a
# browser: the owner's order of 2026-11-14 keeps every real browser out of the tests, and the DevTools calls are what
# decides whether the mockup's code can run. Prints the step's stderr; returns its exit code.
shotsstubrun() { # <case folder> <refused method or ''>
  local d=$1 b=$1/dashboard
  mkdir -p "$b" "$d/out" && printf '<html><body onload="x()"><h1>Plan</h1><script>alert(1)</script></body></html>' > "$d/mock.html" \
    && printf '<p>other</p>\n' > "$d/other.html" \
    && printf '<script src="data.js"></script><script src="app.js"></script>\n' > "$b/index.html" \
    && printf '{"panels": {}}\n' > "$d/snap.json" || fail "the case's pages"
  # stub: a DevTools endpoint in place of the browser, which no test may start (see above).
  cat > "$d/stub" <<'EOF' || fail "the stub browser"
#!/usr/bin/env node
const http = require('http'); const crypto = require('crypto'); const fs = require('fs');
const log = (o) => fs.appendFileSync(process.env.STUB_LOG, JSON.stringify(o) + '\n');
const refused = process.env.STUB_FAIL || ''; const fetchOn = new Map(); let n = 0;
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
  const handle = async (m) => {
    const s = m.sessionId; const reply = (result) => send({ id: m.id, result, sessionId: s });
    log({ method: m.method, params: m.params, session: s || '' });
    if (m.method === refused) return send({ id: m.id, error: { code: -32000, message: 'refused by the stub' }, sessionId: s });
    if (m.method === 'Target.createTarget') { n += 1; return reply({ targetId: `t${n}` }); }
    if (m.method === 'Target.attachToTarget') return reply({ sessionId: `s${m.params.targetId}` });
    if (m.method === 'Fetch.enable') { fetchOn.set(s, m.params.patterns); return reply({}); }
    if (m.method === 'Page.getLayoutMetrics') return reply({ cssContentSize: { x: 0, y: 0, width: 100, height: 500 } });
    if (m.method === 'Runtime.evaluate') return reply({ result: { type: 'number', value: 500 } });
    if (m.method === 'Page.captureScreenshot') return reply({ data: Buffer.from('png').toString('base64') });
    if (m.method !== 'Page.navigate') return reply({});
    const u = m.params.url;
    if (u.startsWith('http:')) {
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
EOF
  chmod +x "$d/stub" || fail "the stub browser"
  # shellcheck disable=SC2034 # HERE is read by shotsbrowse, in the sourced file.
  ( HERE=$SRC; . "$SRC/commands/shots.sh" || exit 1
    STUB_LOG=$d/cdp.log STUB_FAIL=$2 shotsbrowse "$d/stub" "$d/out" "$d/profile" "$d/mock.html" "$b/index.html?tab=rules&dock=closed" "$d/snap.json" 2>&1 )
}

# Bug it catches: the mockup, an untrusted generated page, was opened from disk (file://) with its scripts on, or with
# requests to other hosts let through, or served with no `script-src 'none'; sandbox` CSP or with the files beside it;
# or the Board's page lost its scripts. Each tab is read from the DevTools calls the step made in it.
t_shotscmdmockupsafe() {
  command -v node >/dev/null || fail "node is needed for the browser step"
  local d=$T/$CASE out rc tabs
  local sum='def pos($m; $s): [to_entries[] | select(.value.method == $m and .value.session == $s) | .key] | first;
    . as $a | [.[] | select(.method == "Page.navigate")] | map(.session as $s | {url: .params.url,
      off: ($a | [to_entries[] | select(.value.method == "Emulation.setScriptExecutionDisabled" and .value.session == $s
        and .value.params.value == true) | .key] | first),
      fetch: ($a | pos("Fetch.enable"; $s)), nav: ($a | pos("Page.navigate"; $s)),
      evals: ([$a[] | select(.method == "Runtime.evaluate" and .session == $s)] | length),
      go: [$a[] | select(.method == "Fetch.continueRequest" and .session == $s) | .params.requestId],
      stop: [$a[] | select(.method == "Fetch.failRequest" and .session == $s) | .params.requestId]})'
  rc=0; out=$(shotsstubrun "$d" '') || rc=$?
  [ "$rc" = 0 ] && [ -s "$d/out/mockup-1280.png" ] && [ -s "$d/out/mockup-390.png" ] && [ -s "$d/out/page-1280.png" ] \
    && [ -s "$d/out/page-390.png" ] || fail "the browser step on the stub took no four pictures (exit $rc): $out"
  tabs=$(jq -sc "$sum" "$d/cdp.log") || fail "cdp.log cannot be read: $(head -c 600 "$d/cdp.log")"
  jq -e 'length == 4 and (.[0:2] | all(.url | test("^http://127\\.0\\.0\\.1:[0-9]+/mockup\\.html$")))
    and (.[0:2] | all(.off != null and .fetch != null and .off < .nav and .fetch < .nav and .evals == 0
      and .go == ["own"] and .stop == ["away"]))' <<<"$tabs" >/dev/null \
    || fail "a mockup tab was not opened over 127.0.0.1 with scripts off and other hosts blocked before it loaded: $tabs"
  jq -e '.[2:4] | all(.url | test("^http://127\\.0\\.0\\.1:[0-9]+/index\\.html\\?tab=rules&dock=closed$"))
    and all(.off == null and .fetch == null and .evals == 1)' <<<"$tabs" >/dev/null \
    || fail "the Board's page tab did not run its scripts as before: $tabs"
  ! grep -qF -e 'file://' -e "$d/mock.html" "$d/cdp.log" || fail "the mockup's file reached the browser: $(grep -F -e 'file://' -e "$d/mock.html" "$d/cdp.log")"
  jq -se --arg body "$(cat "$d/mock.html")" '[.[] | select(.fetched // "" | test("/mockup\\.html$"))] as $m
    | ($m | length) == 2 and ($m | all(.status == 200 and .csp == "script-src '\''none'\''; sandbox" and .body == $body))
    and ([.[] | select(.fetched // "" | test("/other\\.html$")) | .status] | length > 0 and all(. == 404))' "$d/cdp.log" >/dev/null \
    || fail "the mockup's origin did not serve the mockup alone under its CSP: $(grep -F fetched "$d/cdp.log")"
}

# Bug it catches: a browser that refuses to turn scripts off still had the mockup loaded (fail open). The step must end
# 1 with no tab asked to load any page and no picture.
t_shotscmdmockupfailclosed() {
  command -v node >/dev/null || fail "node is needed for the browser step"
  local d=$T/$CASE out rc
  rc=0; out=$(shotsstubrun "$d" Emulation.setScriptExecutionDisabled) || rc=$?
  [ "$rc" = 1 ] && grep -qF 'refused by the stub' <<<"$out" || fail "a refused script switch did not end the step 1 (exit $rc): $out"
  ! grep -qF -e '"Page.navigate"' -e '"fetched"' "$d/cdp.log" || fail "a page was loaded though scripts could not be turned off: $(cat "$d/cdp.log")"
  [ -z "$(ls -A "$d/out" 2>/dev/null)" ] || fail "a picture was taken though scripts could not be turned off: $(ls "$d/out")"
}
