#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh shots <mockup> <page>` (commands/shots.sh), a card's one browser step. No case starts a
# browser (the owner's order of 2026-11-14): a case of the whole command has an empty browsers folder
# (SHOTS_BROWSERS), so a run that passes the command's checks ends 6, "no browser on this host", before any browser
# step; a case of the browser step (shotsbrowse) runs it on a stub DevTools endpoint in place of the browser, and
# t_shotscmdpageinert installs that stub as the browser of the whole command.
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

# Bug it catches: the brief's shots line (mockupshots(), lib/mockup.sh) told a Board card to run shots <mockup> <page>
# alone, which shots refuses (exit 2) for the Board's page of a worktree (no data.js beside it), so the card had no
# pictures. The line names --data <snapshot.json>, and shots run as the line says, on that page, passes its checks.
t_shotscmdbriefdata() {
  local out rc b=$T/$CASE/dashboard
  setup '[]'
  mkdir -p "$b" "$T/$CASE/none" && printf '<p>m</p>\n' > "$T/$CASE/w.mockup.html" \
    && printf '<script src="data.js"></script><script src="app.js"></script>\n' > "$b/index.html" \
    && echo '{"panels": {}}' > "$T/$CASE/snap.json" || fail "the Board's folder"
  fx_in 'mockupshots "$T/$CASE/w"'
  grep -qF 'conveyor.sh shots <mockup> <page> --data <snapshot.json>' "$T/$CASE/run.out" \
    || fail "the brief's shots line gives the Board's page no --data <snapshot.json>: $(cat "$T/$CASE/run.out")"
  out=$(cd "$R" && SHOTS_BROWSERS=$T/$CASE/none loop shots "$T/$CASE/w.mockup.html" "$b/index.html" --data "$T/$CASE/snap.json" 2>&1); rc=$?
  [ "$rc" = 6 ] || fail "shots on the Board's page as the brief's line says was refused (exit $rc, not 6): $out"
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
  mkdir -p "$b" "$d/out" && printf '<script src="data.js"></script><script src="app.js"></script>\n' > "$b/index.html" \
    && printf '{"panels": {}}\n' > "$d/snap.json" || fail "the case's pages"
  shotsstub "$d" "$d/stub"
  # shellcheck disable=SC2034 # HERE is read by shotsbrowse, in the sourced file.
  ( HERE=$SRC; . "$SRC/commands/shots.sh" || exit 1
    STUB_LOG=$d/cdp.log STUB_FAIL=$2 shotsbrowse "$d/stub" "$d/out" "$d/profile" "$d/mock.html" "$b/index.html?tab=rules&dock=closed" "$d/snap.json" 1 2>&1 )
}
# The stub browser at <program path>, and in <case folder> the mockup (mock.html, with a script payload) and an
# other.html beside it: see shotsstubrun.
shotsstub() { # <case folder> <program path>
  local d=$1
  mkdir -p "${2%/*}" && printf '<html><body onload="x()"><h1>Plan</h1><script>alert(1)</script></body></html>' > "$d/mock.html" \
    && printf '<p>other</p>\n' > "$d/other.html" || fail "the case's pages"
  # stub: a DevTools endpoint in place of the browser, which no test may start (see above).
  cat > "$2" <<'EOF' || fail "the stub browser"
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
  chmod +x "$2" || fail "the stub browser"
}
# Each tab of <cdp.log>, in the order it was asked to load a page: its address, the log positions of its script
# switch (off), Fetch.enable (fetch) and Page.navigate (nav), its Runtime.evaluate count, and the paused requests it
# let through (go) and failed (stop).
shotstabs() { # <cdp.log>
  jq -sc 'def pos($m; $s): [to_entries[] | select(.value.method == $m and .value.session == $s) | .key] | first;
    . as $a | [.[] | select(.method == "Page.navigate")] | map(.session as $s | {url: .params.url,
      off: ($a | [to_entries[] | select(.value.method == "Emulation.setScriptExecutionDisabled" and .value.session == $s
        and .value.params.value == true) | .key] | first),
      fetch: ($a | pos("Fetch.enable"; $s)), nav: ($a | pos("Page.navigate"; $s)),
      evals: ([$a[] | select(.method == "Runtime.evaluate" and .session == $s)] | length),
      go: [$a[] | select(.method == "Fetch.continueRequest" and .session == $s) | .params.requestId],
      stop: [$a[] | select(.method == "Fetch.failRequest" and .session == $s) | .params.requestId]})' "$1"
}

# A nightly test copy can lack node_modules. Check independently of shots so a broken render cannot pass as a fallback.
shotsnojsdom() {
  local rc=0
  node -e 'try { require.resolve("jsdom", { paths: [process.argv[1]] }); }
    catch (e) { if (e.code === "MODULE_NOT_FOUND") process.exit(2); throw e; }' "$SRC/../.claude/scripts" || rc=$?
  [ "$rc" = 0 ] || [ "$rc" = 2 ] || fail "cannot check for jsdom (exit $rc)"
  [ "$rc" = 2 ]
}

# Bug it catches: the mockup, an untrusted generated page, was opened from disk (file://) with its scripts on, or with
# requests to other hosts let through, or served with no `script-src 'none'; sandbox` CSP or with the files beside it;
# or the Board's page lost its scripts. Each tab is read from the DevTools calls the step made in it.
# Bug it catches too (F1 of #3266's follow-up): the step shot only 1280 and 390 px, so no card could see the Plan
# view's layout at 660 px; each of the mockup and the page must have a 660 px picture.
t_shotscmdmockupsafe() {
  command -v node >/dev/null || fail "node is needed for the browser step"
  local d=$T/$CASE out rc tabs w f body
  rc=0; out=$(shotsstubrun "$d" '') || rc=$?
  [ "$rc" = 0 ] || fail "the browser step on the stub failed (exit $rc): $out"
  for w in 1280 660 390; do for f in mockup page; do
    [ -s "$d/out/$f-$w.png" ] || fail "the browser step on the stub took no $f-$w.png: $(ls "$d/out") $out"
  done; done
  tabs=$(shotstabs "$d/cdp.log") || fail "cdp.log cannot be read: $(head -c 600 "$d/cdp.log")"
  jq -e 'length == 6 and (.[0:3] | all(.url | test("^http://127\\.0\\.0\\.1:[0-9]+/mockup\\.html$")))
    and (.[0:3] | all(.off != null and .fetch != null and .off < .nav and .fetch < .nav and .evals == 0
      and .go == ["own"] and .stop == ["away"]))' <<<"$tabs" >/dev/null \
    || fail "a mockup tab was not opened over 127.0.0.1 with scripts off and other hosts blocked before it loaded: $tabs"
  jq -e '.[3:6] | all(.url | test("^http://127\\.0\\.0\\.1:[0-9]+/index\\.html\\?tab=rules&dock=closed$"))
    and all(.off == null and .fetch == null and .evals == 1)' <<<"$tabs" >/dev/null \
    || fail "the Board's page tab did not run its scripts as before: $tabs"
  ! grep -qF -e 'file://' -e "$d/mock.html" "$d/cdp.log" || fail "the mockup's file reached the browser: $(grep -F -e 'file://' -e "$d/mock.html" "$d/cdp.log")"
  body='<html><head></head><body><h1>Plan</h1></body></html>'
  if shotsnojsdom; then
    [[ $out == *"jsdom cannot be loaded"* ]] || fail "no warning about the undrawn mockup: $out"
    body=$(<"$d/mock.html")
  fi
  jq -se --arg body "$body" '[.[] | select(.fetched // "" | test("/mockup\\.html$"))] as $m
    | ($m | length) == 3 and ($m | all(.status == 200 and .csp == "script-src '\''none'\''; sandbox" and .body == $body))
    and ([.[] | select(.fetched // "" | test("/other\\.html$")) | .status] | length > 0 and all(. == 404))' "$d/cdp.log" >/dev/null \
    || fail "the mockup's origin did not serve the mockup alone under its CSP: $(grep -F fetched "$d/cdp.log")"
}

# Bug it catches (F1 of #3266's second follow-up): the mockup was shot from its file with scripts off, so a mockup its
# scripts draw (the approved Plan mockup is one) showed empty, and its Decisions and Mockup lab stages, which only a
# click opens, had no picture at any width. The whole command runs with two --mockup-click labels, its stub browser
# installed as Playwright's, as the finding's proof does: the paths it prints and the views each tab was served are
# read, and a call of the browser step alone would skip the label parsing and the picture check of shots().
t_shotscmdmockupclicks() {
  command -v node >/dev/null || fail "node is needed for the browser step"
  local d=$T/$CASE out rc n
  setup '[]'
  shotsstub "$d" "$d/browsers/chromium-1/chrome-linux/chrome" && : > "$d/browsers/chromium-1/INSTALLATION_COMPLETE" || fail "the stub's browsers folder"
  printf '%s\n' '<!DOCTYPE html><html><body><main id="app"></main><script>' \
    'const app = document.getElementById("app");' \
    'const draw = (s) => { app.innerHTML = `<h1>${s} stage</h1><button>2 Decisions</button><button>3 Mockup lab</button>`; };' \
    'draw("1 Start plan"); app.addEventListener("click", (e) => { if (e.target.tagName === "BUTTON") draw(e.target.textContent); });' \
    '</script></body></html>' > "$d/mock.html" || fail "the case's mockup"
  rc=0; out=$(cd "$R" && SHOTS_BROWSERS=$d/browsers STUB_LOG=$d/cdp.log loop shots "$d/mock.html" "$d/other.html" \
    --mockup-click '2 Decisions' --mockup-click '3 Mockup lab' 2>&1) || rc=$?
  if shotsnojsdom; then
    [[ $rc == 1 && $out == *"the mockup: its scripts failed"* && ! -e $R.shots ]] \
      || fail "shots must refuse clicks without jsdom (exit $rc): $out"
    return 0
  fi
  [ "$rc" = 0 ] && grep -qxF "$R.shots/mockup-1-660.png" <<<"$out" && grep -qxF "$R.shots/mockup-2-660.png" <<<"$out" \
    && [ -s "$R.shots/mockup-1-660.png" ] && [ -s "$R.shots/mockup-2-660.png" ] && [ "$(grep -c '\.png$' <<<"$out")" = 12 ] \
    || fail "shots with two --mockup-click labels did not picture each clicked stage at 660 px (exit $rc): $out"
  for n in '|1 Start plan' '-1|2 Decisions' '-2|3 Mockup lab'; do
    jq -se --arg f "/mockup${n%%|*}.html" --arg h "<h1>${n#*|} stage</h1>" '[.[] | select(.fetched // "" | endswith($f))]
      | length == 3 and all(.status == 200 and (.body | contains($h)) and (.body | contains("<script") | not))' "$d/cdp.log" >/dev/null \
      || fail "the mockup tab mockup${n%%|*}.html was not served the drawn ${n#*|} stage with no script: $(grep -F fetched "$d/cdp.log" | head -c 1500)"
  done
}

# Bug it catches: a generated page from outside the card's checkout, given as both the mockup and the page with no
# --data (the finding's proof), was opened from disk (file://) with its scripts on. Every tab must be the mockup's:
# over 127.0.0.1 under the CSP, scripts off and other hosts blocked before it loads, with no script run in it. The
# whole command runs, its stub browser installed as Playwright's: shots() decides from where the page is whether it
# runs its scripts, so a call of the browser step alone cannot show that decision.
t_shotscmdpageinert() {
  command -v node >/dev/null || fail "node is needed for the browser step"
  local d=$T/$CASE out rc tabs
  setup '[]'
  shotsstub "$d" "$d/browsers/chromium-1/chrome-linux/chrome" && : > "$d/browsers/chromium-1/INSTALLATION_COMPLETE" || fail "the stub's browsers folder"
  rc=0; out=$(cd "$R" && SHOTS_BROWSERS=$d/browsers STUB_LOG=$d/cdp.log loop shots "$d/mock.html" "$d/mock.html" 2>&1) || rc=$?
  [ "$rc" = 0 ] && [ -s "$R.shots/page-1280.png" ] && [ -s "$R.shots/page-660.png" ] && [ -s "$R.shots/page-390.png" ] \
    || fail "shots on a generated page given twice took no page pictures (exit $rc): $out"
  tabs=$(shotstabs "$d/cdp.log") || fail "cdp.log cannot be read: $(head -c 600 "$d/cdp.log")"
  jq -e 'length == 6 and (.[3:6] | all(.url | test("^http://127\\.0\\.0\\.1:[0-9]+/page\\.html$")))
    and all(.off != null and .fetch != null and .off < .nav and .fetch < .nav and .evals == 0
      and .go == ["own"] and .stop == ["away"])' <<<"$tabs" >/dev/null \
    || fail "a generated page given as the page was not shot inert, as the mockup is: $tabs"
  ! grep -qF -e 'file://' "$d/cdp.log" || fail "the generated page's file reached the browser: $(grep -F 'file://' "$d/cdp.log")"
  jq -se --arg body "$(cat "$d/mock.html")" '[.[] | select(.fetched // "" | test("/page\\.html$"))]
    | length == 3 and all(.status == 200 and .csp == "script-src '\''none'\''; sandbox" and .body == $body)' "$d/cdp.log" >/dev/null \
    || fail "the page's origin did not serve the page alone under its CSP: $(grep -F fetched "$d/cdp.log")"
  # Bug it catches: the installed Board in a folder of its own (CONVEYOR_DASHBOARD_DIR, outside the checkout and the
  # state folder) lost its scripts, or shots() did not pass its trust result to the browser step. Its page, a copy of a
  # committed page with data.js beside it, must run its scripts: no script switch, no Fetch, one settle evaluated.
  mkdir -p "$R/docs" "$d/board" && printf '<script src="data.js"></script><script src="app.js"></script>\n' > "$R/docs/board.html" \
    && git -C "$R" add docs/board.html && git -C "$R" commit -qm board && cp "$R/docs/board.html" "$d/board/index.html" \
    && echo 'window.DASH = {"panels": {}};' > "$d/board/data.js" && rm -f "$d/cdp.log" || fail "the installed Board's folder"
  rc=0; out=$(cd "$R" && SHOTS_BROWSERS=$d/browsers STUB_LOG=$d/cdp.log loop shots "$d/mock.html" "$d/board/index.html" 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "shots on the installed Board outside the checkout took no pictures (exit $rc): $out"
  tabs=$(shotstabs "$d/cdp.log") || fail "cdp.log cannot be read: $(head -c 600 "$d/cdp.log")"
  jq -e 'length == 6 and (.[3:6] | all(.url | startswith("file://") and endswith("/board/index.html?dock=closed"))
    and all(.off == null and .fetch == null and .evals == 1))' <<<"$tabs" >/dev/null \
    || fail "the installed Board outside the checkout was not shot with its scripts on: $tabs"
}

# Bug it catches: the page's own text decided whether its scripts run, so a generated page with the Board's script
# tag in a comment ran its code, and a checked-in page that loads no app.js (the demo) lost its scripts. A page of the
# checkout runs, and so does a copy of a committed page (the installed Board, in the state folder or a folder of its
# own); a page from anywhere else (beside the checkout, a stored mockup, a link out of the checkout, a generated file
# in the Board's folder) does not.
t_shotscmdtrusted() {
  local d=$T/$CASE out
  setup '[]'
  mkdir -p "$R/docs/demo" "$ST/dashboard" "$ST/mockups" "$d/board" && printf '<script>fill()</script>\n' > "$R/docs/demo/index.html" \
    && printf '<!-- <script src="app.js"></script> --><script>alert(1)</script>\n' > "$d/gen.html" \
    && cp "$d/gen.html" "$R.mockup.html" && cp "$d/gen.html" "$ST/mockups/7.html" && ln -s "$d/gen.html" "$R/docs/gen.html" \
    && cp "$d/gen.html" "$d/board/gen.html" && printf '<script src="app.js"></script>\n' > "$R/docs/board.html" \
    && git -C "$R" add docs/board.html && git -C "$R" commit -qm board \
    && cp "$R/docs/board.html" "$ST/dashboard/index.html" && cp "$R/docs/board.html" "$d/board/index.html" || fail "the case's pages"
  # shellcheck disable=SC2034 # MAIN is read by shotstrusted, in the sourced file.
  out=$(MAIN=$R; . "$SRC/lib/portable.sh" && . "$SRC/commands/shots.sh" || exit 9
    for f in "$R/docs/demo/index.html" "$ST/dashboard/index.html" "$d/board/index.html" "$d/gen.html" "$R.mockup.html" \
      "$ST/mockups/7.html" "$R/docs/gen.html" "$d/board/gen.html"; do
      if shotstrusted "$f" "$R"; then echo "runs ${f#"$T/$CASE/"}"; else echo "inert ${f#"$T/$CASE/"}"; fi
    done)
  [ "$out" = "runs main/docs/demo/index.html
runs main/conveyor/state/dashboard/index.html
runs board/index.html
inert gen.html
inert main.mockup.html
inert main/conveyor/state/mockups/7.html
inert main/docs/gen.html
inert board/gen.html" ] || fail "shotstrusted took the wrong pages as trusted: $out"
}

# Bug it catches: a project with no Board source of its own installs the plugin's Board (dashboard.sh), so its
# index.html in the state folder is a copy of no file in the project's HEAD, and shots took the picture with no scripts.
# The Board service may run another plugin version than shots (after an upgrade), and its page is then a copy of that
# plugin's Board: the plugin this machine's service file names, read as board_dir_ reads it (board_service_): the
# systemd unit on Linux (sys.html), the launchd agent on a Mac, its &amp; undone (mac.html). The other OS's file is
# not read. A copy of the engine's own plugin Board runs too (eng.html); a page with other bytes (gen.html) does not.
# HOME is the case's own folder, so no host service file is read. Bug: a home with both service files (h3: a Linux
# home moved to a Mac keeps its old systemd unit) read the systemd unit alone, so the launchd agent's Board (mac.html)
# ran no scripts on the Mac. Bug (h4): shots kept the first line of a service path of two lines (a path with a
# newline, or two ExecStart lines) and ran the scripts of a Board (sys.html) that the service does not run.
t_shotscmdtrustedplugin() {
  local d=$T/$CASE out f p want
  setup '[]'
  # The Board each home's service names on this OS: h1 has the systemd unit alone, h2 the launchd agent alone, h3 both.
  # h4 has both, each naming a path of two lines whose first line is the sys plugin's: no service Board runs.
  local svc; if [ "$(uname -s)" = Darwin ]; then svc=('' mac mac ''); else svc=(sys '' sys ''); fi
  for p in "$d/eng" "$d/sys" "$d/a&b"; do
    mkdir -p "$p/conveyor" "$p/.claude/scripts" "$p/.claude/dashboard/parts" \
      && printf '<script src="app.js"></script><!-- %s -->\n' "${p##*/}" > "$p/.claude/dashboard/parts/index.html" || fail "the plugin $p"
  done
  mkdir -p "$ST/dashboard" "$d/h1/.config/systemd/user" "$d/h2/Library/LaunchAgents" "$d/h3" \
    "$d/h4/.config/systemd/user" "$d/h4/Library/LaunchAgents" \
    && cp "$d/eng/.claude/dashboard/parts/index.html" "$ST/dashboard/eng.html" \
    && cp "$d/sys/.claude/dashboard/parts/index.html" "$ST/dashboard/sys.html" \
    && cp "$d/a&b/.claude/dashboard/parts/index.html" "$ST/dashboard/mac.html" \
    && printf '<script src="app.js"></script><!-- other -->\n' > "$ST/dashboard/gen.html" \
    && printf '[Service]\nExecStart="/bin/bash" "%s" --loop\n' "$d/sys/.claude/scripts/dashboard.sh" > "$d/h1/.config/systemd/user/dashboard.service" \
    && printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>ProgramArguments</key><array><string>/bin/bash</string><string>%s</string><string>--loop</string></array></dict></plist>\n' \
      "$d/a&amp;b/.claude/scripts/dashboard.sh" > "$d/h2/Library/LaunchAgents/com.conveyor.dashboard.plist" \
    && cp -R "$d/h1/.config" "$d/h2/Library" "$d/h3/" \
    && printf '[Service]\nExecStart="/bin/bash" "%s" --loop\nExecStart="/bin/bash" "%s" --loop\n' "$d/sys/.claude/scripts/dashboard.sh" \
      "$d/eng/.claude/scripts/dashboard.sh" > "$d/h4/.config/systemd/user/dashboard.service" \
    && printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>ProgramArguments</key><array><string>/bin/bash</string><string>%s\n%s</string><string>--loop</string></array></dict></plist>\n' \
      "$d/sys/.claude/scripts/dashboard.sh" "$d/eng/.claude/scripts/dashboard.sh" > "$d/h4/Library/LaunchAgents/com.conveyor.dashboard.plist" \
    || fail "the case's pages"
  # shellcheck disable=SC2034 # MAIN and HERE are read by shotstrusted, in the sourced file.
  out=$(MAIN=$R; HERE=$d/eng/conveyor; . "$SRC/lib/portable.sh" && . "$SRC/commands/shots.sh" || exit 9
    for h in h1 h2 h3 h4; do
      for f in eng sys mac gen; do
        if HOME=$d/$h shotstrusted "$ST/dashboard/$f.html" "$R"; then echo "$h runs $f"; else echo "$h inert $f"; fi
      done
    done)
  want=$(for i in 1 2 3 4; do
      for f in eng sys mac gen; do
        if [ "$f" = eng ] || [ "$f" = "${svc[i - 1]}" ]; then echo "h$i runs $f"; else echo "h$i inert $f"; fi
      done
    done)
  [ "$out" = "$want" ] || fail "shotstrusted on installed plugin Boards (h1: systemd unit, h2: launchd agent, h3: both, h4: a path of two lines) on $(uname -s) gave: $out"
}

# Bug it catches: a page shot with no scripts skipped the snapshot's check, so the output of conveyor.sh snapshot (no
# panels object) was taken as --data. It is refused (exit 2) before the run, whatever the page is.
t_shotscmdbadsnap() {
  local d=$T/$CASE out rc
  setup '[]'
  mkdir -p "$d/none" && printf '<p>m</p>\n' > "$d/m.html" && printf '{"cards": []}\n' > "$d/snap.json" || fail "the case's files"
  out=$(cd "$R" && SHOTS_BROWSERS=$d/none loop shots "$d/m.html" "$d/m.html" --data "$d/snap.json" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == "shots: $d/snap.json: a snapshot has a panels object"*"; no pictures taken" ]] \
    || fail "shots on a page that is not the Board's took a snapshot with no panels object (exit $rc, not 2): $out"
}

# Bug it catches: mockup-diff.mjs loaded jsdom on import, so the check before a run (SHOTS_CHECK, which reads only
# snapshot() and boardPage()) failed on `Cannot find module 'jsdom'` in a plugin copy with no jsdom it can resolve.
# The copy is the script and the one file it imports, in the case folder, with no node_modules above it.
t_shotscmdnojsdom() {
  command -v node >/dev/null || fail "node is needed for the check before a run"
  local d=$T/$CASE out rc
  mkdir -p "$d/p/.claude/scripts" "$d/p/hooks" && cp "$SRC/../.claude/scripts/mockup-diff.mjs" "$d/p/.claude/scripts/" \
    && cp "$SRC/../hooks/cells.js" "$d/p/hooks/" && printf '<script src="app.js"></script>\n' > "$d/index.html" \
    && printf '{"panels": {}}\n' > "$d/snap.json" || fail "the case's files"
  ! (cd "$d" && node -e 'require.resolve("jsdom", { paths: [process.argv[1]] })' "$d/p/.claude/scripts") 2>/dev/null \
    || fail "jsdom resolves from $d/p/.claude/scripts, so the case cannot show a copy with none"
  out=$(. "$SRC/commands/shots.sh" || exit 9
    node --input-type=module -e "$SHOTS_CHECK" "$d/index.html" "$d/p/.claude/scripts/mockup-diff.mjs" "$d/snap.json" 1 2>&1 < /dev/null); rc=$?
  [ "$rc" = 10 ] || fail "the check before a run, with no jsdom to resolve, did not read the Board's page and the snapshot (exit $rc, not 10): $out"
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

# Bug it catches (E3 of #3266's second follow-up): the default `conveyor.sh shots <mockup> <page>`, with no
# --mockup-click (the finding's proof input), pictured the Plan mockup's Start plan stage alone, so its Decisions and
# Mockup lab stages, locked (data-stage buttons disabled) until a plan opens, had no 660 px picture.
t_shotscmdmockupwalk() {
  command -v node >/dev/null || fail "node is needed for the browser step"
  local d=$T/$CASE out rc n
  setup '[]'
  shotsstub "$d" "$d/browsers/chromium-1/chrome-linux/chrome" && : > "$d/browsers/chromium-1/INSTALLATION_COMPLETE" || fail "the stub's browsers folder"
  printf '%s\n' '<!DOCTYPE html><html><body><main id="app"></main><script>' \
    'const app = document.getElementById("app"); const names = ["Start plan", "Decisions", "Mockup lab"]; let open = false, stage = 1;' \
    'const draw = () => { app.innerHTML = names.map((s, i) => `<button data-stage="${i + 1}"${i && !open ? " disabled" : ""}><span>${i + 1}</span><span>${s}</span><span>note</span></button>`).join("")' \
    '  + `<h1>${names[stage - 1]} stage</h1><button id="ex">Open example</button>`; };' \
    'draw(); app.addEventListener("click", (e) => { const b = e.target.closest("button"); if (!b) return;' \
    '  if (b.id === "ex") { open = true; stage = 2; } else stage = Number(b.dataset.stage); draw(); });' \
    '</script></body></html>' > "$d/mock.html" || fail "the case's mockup"
  rc=0; out=$(cd "$R" && SHOTS_BROWSERS=$d/browsers STUB_LOG=$d/cdp.log loop shots "$d/mock.html" "$d/other.html" 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "shots with no --mockup-click failed (exit $rc): $out"
  if shotsnojsdom; then
    [[ $out == *"jsdom cannot be loaded"* && -s $R.shots/mockup-660.png && ! -e $R.shots/mockup-1-660.png ]] \
      || fail "shots without jsdom must report and picture only the original mockup: $out"
    return 0
  fi
  # Views in walk order: Start plan once loaded, Decisions (the unlock), Start plan with the plan open, Mockup lab.
  for n in '|Start plan' '-1|Decisions' '-3|Mockup lab'; do
    grep -qxF "$R.shots/mockup${n%%|*}-660.png" <<<"$out" && [ -s "$R.shots/mockup${n%%|*}-660.png" ] \
      || fail "shots with no --mockup-click printed no 660 px picture mockup${n%%|*}-660.png of the ${n#*|} stage: $out"
    jq -se --arg f "/mockup${n%%|*}.html" --arg h "<h1>${n#*|} stage</h1>" '[.[] | select(.fetched // "" | endswith($f))]
      | length == 3 and all(.status == 200 and (.body | contains($h)) and (.body | contains("<script") | not))' "$d/cdp.log" >/dev/null \
      || fail "the mockup tab mockup${n%%|*}.html was not served the drawn ${n#*|} stage with no script: $(grep -F fetched "$d/cdp.log" | head -c 1500)"
  done
}
