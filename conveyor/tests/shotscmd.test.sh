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
  # Bug it catches (#4529): mockupshots() omitted the default capture widths, inviting uncaptured viewport requirements.
  grep -qF '1280px, 660px, 390px' "$T/$CASE/run.out" && grep -qF 'uncaptured viewport widths' "$T/$CASE/run.out" \
    || fail "the brief's shots line omits default capture widths or viewport rule: $(cat "$T/$CASE/run.out")"
  out=$(cd "$R" && SHOTS_BROWSERS=$T/$CASE/none loop shots "$T/$CASE/w.mockup.html" "$b/index.html" --data "$T/$CASE/snap.json" 2>&1); rc=$?
  [ "$rc" = 6 ] || fail "shots on the Board's page as the brief's line says was refused (exit $rc, not 6): $out"
}

# The browser step (shotsbrowse) run on a stub browser in <case folder>, with <stub mode or ''>: a mockup
# with a script payload and an other.html beside it, and the Board's page (it loads app.js) with a snapshot. The stub
# is a DevTools endpoint that logs each call to cdp.log, answers it, fetches each http page asked for (and /other.html
# of its origin) and, in a tab with Fetch on, pauses one request to that page and one to example.com, each only where
# the tab's Fetch patterns match it, as the browser does: a filter of the mockup's origin alone lets the second through
# unseen, and the case fails. A stub, not a
# browser: the owner's order of 2026-11-14 keeps every real browser out of the tests, and the DevTools calls are what
# decides whether the mockup's code can run. Prints the step's stderr; returns its exit code.
shotsstubrun() { # <case folder> <stub mode or ''> [snapshot]
  local d=$1 b=$1/dashboard
  mkdir -p "$b" "$d/out" && printf '<script src="data.js"></script><script src="app.js"></script>\n' > "$b/index.html" \
    && printf '{"panels": {}}\n' > "$d/snap.json" || fail "the case's pages"
  shotsstub "$d" "$d/stub"
  if shotsnojsdom; then printf '<h1>Plan</h1>' > "$d/mock.html" || fail "static mockup"; fi
  # shellcheck disable=SC2034 # HERE is read by shotsbrowse, in the sourced file.
  ( HERE=$SRC; . "$SRC/commands/shots.sh" || exit 1
    STUB_LOG=$d/cdp.log STUB_FAIL=$2 shotsbrowse "$d/stub" "$d/out" "$d/profile" "$d/mock.html" "$b/index.html?tab=tests&view=settings" "${3:-$d/snap.json}" 1 2>&1 )
}
# The stub browser at <program path>, and in <case folder> the mockup (mock.html, with a script payload) and an
# other.html beside it: see shotsstubrun.
shotsstub() { # <case folder> <program path>
  local d=$1
  mkdir -p "${2%/*}" && printf '<html><body onload="x()"><h1>Plan</h1><script>alert(1)</script></body></html>' > "$d/mock.html" \
    && printf '<p>other</p>\n' > "$d/other.html" || fail "the case's pages"
  # stub: a DevTools endpoint in place of the browser, which no test may start (see above).
  install -m 755 "$SRC/tests/shotsstub.cjs" "$2" || fail "the stub browser"
}
# Each tab of <cdp.log>, in the order it was asked to load a page: its address, the log positions of its script
# switch (off), Fetch.enable (fetch) and Page.navigate (nav), its viewport widths (widths), its Runtime.evaluate count,
# and the paused requests it let through (go) and failed (stop).
shotstabs() { # <cdp.log>
  jq -sc 'def pos($m; $s): [to_entries[] | select(.value.method == $m and .value.session == $s) | .key] | first;
    . as $a | [.[] | select(.method == "Page.navigate")] | map(.session as $s | {url: .params.url,
      off: ($a | [to_entries[] | select(.value.method == "Emulation.setScriptExecutionDisabled" and .value.session == $s
        and .value.params.value == true) | .key] | first),
      fetch: ($a | pos("Fetch.enable"; $s)), nav: ($a | pos("Page.navigate"; $s)),
      reduced: ($a | [to_entries[] | select(.value.method == "Emulation.setEmulatedMedia" and .value.session == $s
        and any(.value.params.features[]; .name == "prefers-reduced-motion" and .value == "reduce")) | .key] | first),
      widths: [$a[] | select(.session == $s and .method == "Emulation.setDeviceMetricsOverride") | .params.width],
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
    [ "$(cat "$d/out/$f-$w.png" 2>/dev/null)" = "png:$w" ] || fail "the browser step on the stub took no $w px $f-$w.png: $(ls "$d/out") $out"
  done; done
  tabs=$(shotstabs "$d/cdp.log") || fail "cdp.log cannot be read: $(head -c 600 "$d/cdp.log")"
  jq -e 'length == 6 and (.[0:3] | all(.url | test("^http://127\\.0\\.0\\.1:[0-9]+/mockup\\.html$")))
    and (.[0:3] | map(.widths) == [[1280,1280],[660,660],[390,390]])
    and (.[0:3] | all(.off != null and .fetch != null and .off < .nav and .fetch < .nav and .evals == 0
      and .go == ["own"] and .stop == ["away"]))' <<<"$tabs" >/dev/null \
    || fail "a mockup tab was not opened over 127.0.0.1 with scripts off and other hosts blocked before it loaded: $tabs"
  # Two frames can catch the Tests settings panel halfway through its fade.
  jq -e '.[3:6] | all(.reduced != null and .reduced < .nav)' <<<"$tabs" >/dev/null \
    || fail "the Board could fade in during capture without reduced motion before navigation: $tabs"
  jq -e '.[3:6] | all(.url | test("^http://127\\.0\\.0\\.1:[0-9]+/index\\.html\\?tab=tests&view=settings&dock=closed$"))
    and map(.widths) == [[1280,1280],[660,660],[390,390]]
    and all(.off == null and .fetch == null and .evals == 1)' <<<"$tabs" >/dev/null \
    || fail "the Board's page tab did not run its scripts as before: $tabs"
  jq -se '[.[] | select(.waited)] | length == 3' "$d/cdp.log" >/dev/null \
    || fail "Board snapshot did not wait for the drawn rows"
  # A live WebSocket delays the picture until the shots server refuses the feed.
  node -e 'const log = require("node:fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(JSON.parse);
    const scripts = log.filter(m => m.method === "Page.addScriptToEvaluateOnNewDocument");
    require("node:assert").strictEqual(scripts.length, 3);
    for (const m of scripts) {
      const window = { WebSocket };
      require("node:vm").runInNewContext(m.params.source, { window });
      require("node:assert").strictEqual(window.WebSocket, undefined);
    }' "$d/cdp.log" || fail "a Board picture could still open the live feed"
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

# Bug it catches: a busy browser or full slot pool spent a run, and two callers could claim the last start.
t_shotscmdquota() {
  setup '[]'
  local d=$T/$CASE
  (
    . "$SRC/commands/shots.sh" || exit 1
    export CALLED=$R HOST=$d/host SHOTS_WAIT=0
    mkdir -p "$d/machine" && : > "$d/data.js" && : > "$d/page.html" || exit 1
    shotsbin() { echo stub; }
    shotstrusted() { return 1; }
    SLOT_HOME=''
    slot_pool() { return 0; }
    slot_take() { return 1; }
    shotsbrowse() {
      local width
      cat "$R.shots.d/count" >> "$d/starts"
      echo mockup > "$2.views"
      for width in $SHOTS_WIDTHS; do
        echo mockup > "$2/mockup-$width.png"
        echo page > "$2/page-$width.png"
      done
    }
    attempt() {
      local status=0
      shots "$d/page.html" "$d/page.html" > "$d/out" 2>&1 || status=$?
      [ "$status" = "$1" ] || { echo "expected shots exit $1, got $status: $(cat "$d/out")"; exit 1; }
    }
    exec {busy}>>"$d/machine/shots.lock" && flock "$busy" || exit 1
    # Codex can read the shared lock but cannot open it for writing.
    chmod 400 "$d/machine/shots.lock" || exit 1
    for i in 1 2 3; do attempt 3; done
    [ ! -s "$R.shots.d/count" ] || exit 2
    exec {busy}>&-
    attempt 1
    grep -q 'no test slot' "$d/out" && [ ! -s "$R.shots.d/count" ] || exit 3
    export SLOT_HOME=1 # The caller already holds a slot.
    attempt 0
    attempt 0
    # Let a second caller use the last run between the first caller's check and its browser lock.
    flock() {
      if [ "$1" = -w ]; then
        ( unset -f flock; attempt 0 ) || exit 4
      fi
      command flock "$@"
    }
    attempt 5
    unset -f flock
    exec {busy}<"$d/machine/shots.lock" && flock -n "$busy" || exit 5
    attempt 5
    [ "$(cat "$d/starts")" = $'1\n2\n3' ] && [ "$(cat "$R.shots.d/count")" = 3 ] && [ -s "$R.shots.d/shots/page-1280.png" ]
  ) || fail "shots charged a wait, lost the last pictures or admitted a fourth start (exit $?)"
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
  if shotsnojsdom; then printf '<h1>Plan</h1>' > "$d/mock.html" || fail "static mockup"; fi
  rc=0; out=$(cd "$R" && SHOTS_BROWSERS=$d/browsers STUB_LOG=$d/cdp.log loop shots "$d/mock.html" "$d/mock.html" 2>&1) || rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$R.shots.d/shots/page-1280.png" 2>/dev/null)" = "png:1280" ] && [ "$(cat "$R.shots.d/shots/page-660.png" 2>/dev/null)" = "png:660" ] && [ "$(cat "$R.shots.d/shots/page-390.png" 2>/dev/null)" = "png:390" ] \
    && [ "$(cat "$R.shots.d/count" 2>/dev/null)" = 1 ] && [ ! -e "$R.shots" ] && [ ! -e "$R.shots.count" ] && [ ! -e "$R.shots.new" ] && [ ! -e "$R.shots.profile" ] \
    || fail "shots on a generated page given twice took no page pictures under .shots.d/shots at 1280, 660 and 390 px, or wrote legacy .shots* paths (exit $rc): $out"
  tabs=$(shotstabs "$d/cdp.log") || fail "cdp.log cannot be read: $(head -c 600 "$d/cdp.log")"
  jq -e 'length == 6 and (.[3:6] | all(.url | test("^http://127\\.0\\.0\\.1:[0-9]+/page\\.html$")))
    and (.[0:3] | map(.widths) == [[1280,1280],[660,660],[390,390]])
    and (.[3:6] | map(.widths) == [[1280,1280],[660,660],[390,390]])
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
  jq -e 'length == 6 and (.[3:6] | all(.url | test("^http://127\\.0\\.0\\.1:[0-9]+/index\\.html\\?dock=closed$"))
    and map(.widths) == [[1280,1280],[660,660],[390,390]]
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
# Bug (h5): units-feed-dir.sh read only $HOME/.config/systemd/user/dashboard.service, ignoring a custom XDG_CONFIG_HOME.
t_shotscmdtrustedplugin() {
  local d=$T/$CASE out f p want
  setup '[]'
  # The Board each home's service names on this OS: h1 has the systemd unit alone, h2 the launchd agent alone, h3 both.
  # h4 has both, each naming a path of two lines whose first line is the sys plugin's: no service Board runs.
  # h5 has the systemd unit only under custom XDG_CONFIG_HOME ($d/h5-cfg), not under $HOME/.config.
  local svc; if [ "$(uname -s)" = Darwin ]; then svc=('' mac mac '' ''); else svc=(sys '' sys '' sys); fi
  for p in "$d/eng" "$d/sys" "$d/a&b"; do
    mkdir -p "$p/conveyor" "$p/.claude/scripts" "$p/.claude/dashboard/parts" \
      && printf '<script src="app.js"></script><!-- %s -->\n' "${p##*/}" > "$p/.claude/dashboard/parts/index.html" || fail "the plugin $p"
  done
  mkdir -p "$ST/dashboard" "$d/h1/.config/systemd/user" "$d/h2/Library/LaunchAgents" "$d/h3" \
    "$d/h4/.config/systemd/user" "$d/h4/Library/LaunchAgents" "$d/h5" "$d/h5-cfg/systemd/user" \
    && cp "$d/eng/.claude/dashboard/parts/index.html" "$ST/dashboard/eng.html" \
    && cp "$d/sys/.claude/dashboard/parts/index.html" "$ST/dashboard/sys.html" \
    && cp "$d/a&b/.claude/dashboard/parts/index.html" "$ST/dashboard/mac.html" \
    && printf '<script src="app.js"></script><!-- other -->\n' > "$ST/dashboard/gen.html" \
    && printf '[Service]\nExecStart="/bin/bash" "%s" --loop\n' "$d/sys/.claude/scripts/dashboard.sh" > "$d/h1/.config/systemd/user/dashboard.service" \
    && cp "$d/h1/.config/systemd/user/dashboard.service" "$d/h5-cfg/systemd/user/dashboard.service" \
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
    for h in h1 h2 h3 h4 h5; do
      for f in eng sys mac gen; do
        if [ "$h" = h5 ]; then xdg=$d/h5-cfg; else xdg=''; fi
        if HOME=$d/$h XDG_CONFIG_HOME=$xdg shotstrusted "$ST/dashboard/$f.html" "$R"; then echo "$h runs $f"; else echo "$h inert $f"; fi
      done
    done)
  want=$(for i in 1 2 3 4 5; do
      for f in eng sys mac gen; do
        if [ "$f" = eng ] || [ "$f" = "${svc[i - 1]}" ]; then echo "h$i runs $f"; else echo "h$i inert $f"; fi
      done
    done)
  [ "$out" = "$want" ] || fail "shotstrusted on installed plugin Boards (h1: systemd unit, h2: launchd agent, h3: both, h4: a path of two lines, h5: custom XDG_CONFIG_HOME) on $(uname -s) gave: $out"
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

# External pages with snapshot data got a Board query and waited for a feed they never load.
# Bug it catches too: serve() did not answer GET /api/*, /me, /terminal or /pulse from --data/disk, breaking embedded Terminal/Pulse shots.
t_shotscmdexternal() {
  local d=$T/$CASE out
  shotsstub "$d" "$d/stub"
  printf '<p>term</p>\n' > "$d/terminal.html" && printf '<p>pulse</p>\n' > "$d/pulse.html" || fail "pages"
  mkdir -p "$d/out" && echo '{"panels":{},"api":{"api/terms":{"mode":"local"},"api/me":{"local":true},"plan/mockup":"raw"}}' > "$d/snap.json" || fail "snapshot"
  out=$(. "$SRC/commands/shots.sh" || exit 9
    HERE=$SRC STUB_LOG=$d/cdp.log STUB_FAIL=api shotsbrowse "$d/stub" "$d/out" "$d/profile" "$d/other.html" "$d/other.html?q=1#top" "$d/snap.json" 1 2>&1) || fail "$out"
  jq -se '([.[] | select(.method == "Page.navigate") | .params.url][-3:] | all(endswith("/other.html?q=1#top")))
    and ([.[] | select(.method == "Runtime.evaluate")] | length == 3) and all(.waited | not)
    and ([.[] | select(has("apiStatus"))] | length == 3 and all(.apiStatus == 200 and (.apiBody | fromjson).mode == "local" and .mockupApiStatus == 404 and .meStatus == 200 and (.meBody | fromjson).local == true and .termStatus == 200 and .pulseStatus == 200))' "$d/cdp.log" >/dev/null \
    || fail "external page got a dock/DASH wait or bad snapshot api response"
  # Bug it catches (E1, E2): clickStep accepted Pulse errors/timeouts, skipped broken checks after click, spun 10 s on non-iframe clicks, and settle read tab once before auto-open.
  local mwant sel rc; printf '<script src="app.js"></script>\n' > "$d/board.html"
  for mwant in 'term-auto:0:' 'click-notice:7:Could not load Pulse (404)' 'click-auth:7:Session expired' 'click-timeout:7:timed out' 'click-script:8:/pulse.js' 'click-display:0:'; do
    IFS=: read -r mode want msg <<<"$mwant"; sel=''; [[ $mode == click-* ]] && sel='#btn-pulse'; [[ $mode == click-display ]] && sel='#btn-display'
    rm -rf "$d/out" && mkdir -p "$d/out" && : > "$d/cdp.log" && rc=0
    out=$(. "$SRC/commands/shots.sh" || exit 9; HERE=$SRC STUB_LOG=$d/cdp.log STUB_FAIL=$mode SHOTS_CLICK=$sel SHOTS_WIDTHS=660 shotsbrowse "$d/stub" "$d/out" "$d/profile" "$d/other.html" "$d/board.html" "$d/snap.json" 1 2>&1) || rc=$?
    [ "$rc" = "$want" ] && { [ -z "$msg" ] || [[ $out == *"$msg"* ]]; } \
      && { if [ "$want" = 0 ]; then [ -s "$d/out/page-660.png" ]; else [ ! -e "$d/out/page-660.png" ]; fi; } \
      || fail "$mode gave exit $rc (want $want): $out"
    [ "$mode" != click-display ] || jq -se 'any(.[]; .clickMode == "click-display" and .clickTicks == 0)' "$d/cdp.log" >/dev/null || fail "click-display polled for an iframe"
  done
}

# Only the command publishes the good widths and charges the round. The stub fails just the phone view.
shotsfailedview() {
  local d=$T/$CASE out rc=0
  setup '[]'
  shotsstub "$d" "$d/browsers/chromium-1/chrome-linux/chrome" && : > "$d/browsers/chromium-1/INSTALLATION_COMPLETE" || fail "stub browser"
  printf '<script src="app.js"></script>\n' > "$R/index.html" || fail "Board page"
  echo '{"panels":{},"api":{"api/part/tests/sample":{"panels":{"tests":{"data":{"tests":{"files":["a"]}}}}}}}' > "$d/snap.json"
  if shotsnojsdom; then printf '<h1>Plan</h1>' > "$d/mock.html" || fail "static mockup"; fi
  out=$(cd "$R" && SHOTS_BROWSERS=$d/browsers STUB_LOG=$d/cdp.log STUB_FAIL=$1 loop shots "$d/mock.html" 'index.html?tab=tests&view=explorer' --data "$d/snap.json" 2>&1) || rc=$?
  [ "$rc" = 1 ] && [[ $out == *'view=explorer'*"$2"* && $out == *"$3"* ]] \
    && [[ $1 == rows || $out != *'Check snapshot keys'* ]] \
    && [ -s "$R.shots.d/shots/page-1280.png" ] && [ -s "$R.shots.d/shots/page-660.png" ] \
    && [ ! -e "$R.shots.d/shots/page-390.png" ] && [ "$(cat "$R.shots.d/count")" = "$4" ] \
    || fail "shots did not report $1, keep only drawn views or count the run correctly (exit $rc): $out"
}
# Missing rows used to produce a loading picture and use a try.
t_shotscmdmissingrows() {
  shotsfailedview rows 'api/part/tests/absent' 'Reading the tests' 0
}
# A failed script must name its address and cost a try even when the shell drew.
t_shotscmdbrokencode() {
  shotsfailedview script '/broken.js' 'Rows' 1
}
# An exception caught by drawBody used to refund a try and blame a successful /part reply.
t_shotscmdrendererror() {
  shotsfailedview render 'The Board could not draw Tests' '' 1
}

# Explicit --data used to skip the published Board's row export.
t_shotscmdpublished() {
  local d=$T/$CASE out
  mkdir -p "$d/bin" || fail "stub folder"
  echo 'window.DASH = {"panels":{"tests":{"data":{"repo":"sample","testsRev":"a"}}}};' > "$d/data.js"
  cat > "$d/bin/bash" <<'EOF'
#!/bin/sh
[ "$2 $3 $4" = "--part sample export" ] || exit 1
echo '{"tests":{"tests":{"files":["sample.js"]}}}'
EOF
  chmod +x "$d/bin/bash" || fail "stub export"
  out=$(PATH="$d/bin:$PATH" shotsstubrun "$d" published "$d/data.js") || fail "published Board: $out"
  jq -se 'any(.[].data | strings; contains("sample.js") and (contains("testsRev") | not))' "$d/cdp.log" >/dev/null \
    || fail "the served data.js still lacks the exported rows"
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
  # A scripted mockup used to produce a successful but undrawn picture.
  mkdir -p "$d/p/conveyor/lib" "$d/out" && cp "$SRC/lib/mockup-max.json" "$d/p/conveyor/lib/" || fail "mockup limit"
  shotsstub "$d" "$d/stub"
  rc=0; out=$(. "$SRC/commands/shots.sh" || exit 9
    HERE=$d/p/conveyor STUB_LOG=$d/cdp.log shotsbrowse "$d/stub" "$d/out" "$d/profile" "$d/mock.html" "$d/index.html" "$d/snap.json" 1 2>&1) || rc=$?
  [[ $rc == 1 && $out == *"shots: the mockup: jsdom"* && ! -e $d/cdp.log ]] || fail "scripted mockup without jsdom returned $rc: $out"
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

# Bug it catches: shots pictured only Start plan. Run the command to check the paths it prints and the views
# it serves after unlocking Decisions and Mockup lab at all three widths.
t_shotscmdmockupwalk() {
  command -v node >/dev/null || fail "node is needed for the browser step"
  local d=$T/$CASE out rc n
  setup '[]'
  shotsstub "$d" "$d/browsers/chromium-1/chrome-linux/chrome" && : > "$d/browsers/chromium-1/INSTALLATION_COMPLETE" || fail "the stub's browsers folder"
  local mock=$SRC/../.claude/scripts/__tests__/plan-views.html
  rc=0; out=$(cd "$R" && SHOTS_BROWSERS=$d/browsers STUB_LOG=$d/cdp.log loop shots "$mock" "$d/other.html" 2>&1) || rc=$?
  if shotsnojsdom; then
    [ ! -d "$SRC/../node_modules/jsdom" ] || fail "installed jsdom does not resolve from $SRC/../.claude/scripts"
    [[ $rc == 1 && $out == *jsdom* ]] || fail "scripted mockup without jsdom returned $rc: $out"
    return 0
  fi
  [ "$rc" = 0 ] || fail "shots failed (exit $rc): $out"
  local w control
  for n in '' -1 -2 -3; do
    case $n in
      '') control='Create plan' ;;
      -1) control='Choose option' ;;
      -2) control='Resume plan' ;;
      -3) control='Save mockup' ;;
    esac
    for w in 1280 660 390; do
      grep -qxF "$R.shots.d/shots/mockup$n-$w.png" <<<"$out" && [ -s "$R.shots.d/shots/mockup$n-$w.png" ] \
        || fail "missing $w px picture of $control (mockup$n): $out"
    done
    jq -se --arg f "/mockup$n.html" --arg c "<button>$control</button>" '[.[] | select(.fetched // "" | endswith($f))]
      | length == 3 and all(.status == 200 and (.body | contains($c)) and (.body | contains("<script") | not))' "$d/cdp.log" >/dev/null \
      || fail "mockup$n.html must serve the drawn $control view without scripts at all three widths"
  done
  [ "$(grep -c '\.png$' <<<"$out")" = 15 ] || fail "expected four mockup views and the page at three widths: $out"
}

# Bug it catches: inside buildersandbox(), conveyor.sh shots exited 1 because records.sh:24 called keepcards() on a
# read-only <state>/cards-folder, and shots.sh wrote temp files and renamed onto .shots.d/shots inside the read-only
# cards folder. With CONVEYOR_CARDS unset, <state>, cards and .shots.d read-only, and only .shots.d/shots and
# .shots.d/count writable (matching buildersandbox()), shots must succeed, clear stale files in place, and bump count.
t_shotscmdsandbox() {
  command -v node >/dev/null || fail "node is needed for the browser step"
  local d=$T/$CASE cards=$T/$CASE/cards wt=$T/$CASE/cards/c7 out rc
  setup '[]'
  git -C "$R" worktree add -q --detach "$wt" || fail "card worktree"
  mkdir -p "$d/none" "$wt.briefs" "$wt.shots.d/shots" && : > "$wt.shots.d/shots/stale.png" && : > "$wt.shots.d/count" || fail "shots paths"
  shotsstub "$d" "$d/browsers/chromium-1/chrome-linux/chrome" && : > "$d/browsers/chromium-1/INSTALLATION_COMPLETE" || fail "stub browser"
  if shotsnojsdom; then printf '<h1>Plan</h1>' > "$d/mock.html" || fail "static mockup"; fi
  rm -f "$ST/cards-folder" && chmod a-w "$ST" "$cards" "$wt.shots.d" || fail "read-only mounts"
  rc=0; out=$(cd "$wt" && env -u CONVEYOR_CARDS CONVEYOR_MAIN="$R" SHOTS_BROWSERS="$d/none" bash "$SRC/conveyor.sh" shots "$d/mock.html" "$d/other.html" 2>&1) || rc=$?
  [ "$rc" = 6 ] && [ "$out" = "shots: no browser on this host" ] || { chmod u+w "$ST" "$cards" "$wt.shots.d"; fail "shots with read-only state folder and no browser did not get past records.sh (exit $rc): $out"; }
  rc=0; out=$(cd "$wt" && env -u CONVEYOR_CARDS CONVEYOR_MAIN="$R" SHOTS_BROWSERS="$d/browsers" STUB_LOG="$d/cdp.log" bash "$SRC/conveyor.sh" shots "$d/mock.html" "$d/other.html" 2>&1) || rc=$?
  chmod u+w "$ST" "$cards" "$wt.shots.d" || fail "restore perms"
  [ "$rc" = 0 ] || fail "shots failed with read-only state and cards folders (exit $rc): $out"
  [ ! -e "$ST/cards-folder" ] || fail "shots created $ST/cards-folder"
  [ ! -e "$wt.shots.d/shots/stale.png" ] || fail "shots did not clear stale file in $wt.shots.d/shots"
  [ -s "$wt.shots.d/shots/page-1280.png" ] && [ "$(cat "$wt.shots.d/count")" = 1 ] || fail "shots did not write page-1280.png and bump .shots.d/count: $out"
  [ ! -e "$wt.shots" ] && [ ! -e "$wt.shots.count" ] && [ ! -e "$wt.shots.d/new" ] && [ ! -e "$wt.shots.d/profile" ] && [ ! -e "$wt.shots.d/new.late" ] && [ ! -e "$wt.shots.d/new.views" ] || fail "shots left legacy or scratch files in $cards"
  # Verify buildersandbox() mounts .shots.d/shots and .shots.d/count writable on Linux and macOS, creates no legacy
  # .shots/.shots.count paths, and rejects symlinks at .shots.d, .shots.d/shots or .shots.d/count.
  FXWT=$wt fx_in 'wt=$FXWT
    . "$HERE/lib/buildersandbox.sh"
    cd "$wt" || exit 1
    KEEP=(); p_darwin() { return 1; }; buildersandbox "$wt" || exit 2
    k=$(printf "%s\n" "${KEEP[@]}")
    grep -qxF "$wt.shots.d/shots" <<<"$k" || { echo "missing linux .shots.d/shots bind"; exit 3; }
    grep -qxF "$wt.shots.d/count" <<<"$k" || { echo "missing linux .shots.d/count bind"; exit 4; }
    [ ! -e "$wt.shots" ] && [ ! -e "$wt.shots.count" ] || { echo "created legacy .shots* path"; exit 5; }
    KEEP=(); p_darwin() { return 0; }; buildersandbox "$wt" || exit 6
    [[ " ${KEEP[*]} " == *"SHOTS=$wt.shots.d/shots"* && " ${KEEP[*]} " == *"SHOTSCOUNT=$wt.shots.d/count"* ]] || { echo "missing darwin params"; exit 7; }
    [[ " ${KEEP[*]} " == *"(require-not (subpath (param \"SHOTS\")))"* && " ${KEEP[*]} " == *"(require-not (literal (param \"SHOTSCOUNT\")))"* ]] || { echo "missing darwin rules"; exit 8; }
    rm -rf "$wt.shots.d" && ln -s "$T/$CASE" "$wt.shots.d" && buildersandbox "$wt" 2>"$T/$CASE/sb.err" && { echo "accepted .shots.d symlink"; exit 9; }
    rm -f "$wt.shots.d" && mkdir -p "$wt.shots.d" && ln -s "$T/$CASE" "$wt.shots.d/shots" && buildersandbox "$wt" 2>"$T/$CASE/sb2.err" && { echo "accepted .shots.d/shots symlink"; exit 10; }
    rm -f "$wt.shots.d/shots" && mkdir -p "$wt.shots.d/shots" && ln -s "$T/$CASE/sb.err" "$wt.shots.d/count" && buildersandbox "$wt" 2>"$T/$CASE/sb3.err" && { echo "accepted .shots.d/count symlink"; exit 11; }
    grep -qF "cannot isolate builder writes" "$T/$CASE/sb.err" && grep -qF "cannot isolate builder writes" "$T/$CASE/sb2.err" && grep -qF "unsafe builder file" "$T/$CASE/sb3.err"'
  [ "$RC" = 0 ] || fail "buildersandbox shot mount/symlink checks failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (F2, E3, #4496 F1, E1): shots.sh wrote every view to page-<wd>.png, mockup-run.mjs ignored aria-pressed
# pickers, and this test used an empty or synthetic snapshot instead of the approved failure-state snapshot so it passed
# even when Release omitted "Release anyway", Push & Checks showed fix card #42 or wrong grouping, and both omitted
# "Show output". Build the snapshot via helpers/shots-failure-snap.mjs (the same file used for captures), run shots at
# all 3 default widths, assert data.js serves that exact snapshot (keeping the extra page inert), and check it in jsdom.
t_shotscmdmultipage() {
  command -v node >/dev/null || fail "node is needed for the browser step"
  local d=$T/$CASE b=$T/$CASE/dashboard out rc=0 tabs f fixed_now=1797768000000
  setup '[]'
  if shotsnojsdom; then return 0; fi
  mkdir -p "$b" "$R/docs" && printf '<script src="data.js"></script><script src="app.js"></script>\n' > "$b/index.html" \
    && cp "$b/index.html" "$R/docs/board.html" && git -C "$R" add docs/board.html 2>/dev/null || true
  # Pin Date.now() (distinct from helpers T0) so this cacheable test has no wall-time dependency (realclock.test.sh:351).
  node --max-old-space-size=4096 --import="data:text/javascript,Date.now=()=>${fixed_now};" \
    "$SRC/tests/helpers/shots-failure-snap.mjs" \
    "$SRC/../.claude/scripts/__tests__/dashboard-view.helpers.mjs" "$d/snap.json" || fail "snapshot fixture"
  printf '<html><body><div class="pick"><button data-v="a" aria-pressed="true">One</button><button data-v="b" aria-pressed="false">Two</button><button data-v="c" aria-pressed="false">Three</button></div><section id="v-a">A</section><section id="v-b" hidden>B</section><section id="v-c" hidden>C</section><script>document.querySelector(".pick").addEventListener("click",(e)=>{const v=e.target.dataset.v;if(!v)return;for(const x of document.querySelectorAll(".pick button"))x.setAttribute("aria-pressed",x.dataset.v===v);for(const k of["a","b","c"])document.getElementById("v-"+k).hidden=k!==v;});</script></body></html>' > "$d/picker.html" \
    && printf '<p>untrusted</p>\n' > "$d/untrusted.html" \
    && shotsstub "$d" "$d/browsers/chromium-1/chrome-linux/chrome" && : > "$d/browsers/chromium-1/INSTALLATION_COMPLETE" || fail "fixtures"
  out=$(cd "$R" && SHOTS_BROWSERS=$d/browsers STUB_LOG=$d/cdp.log STUB_FAIL=data \
    loop shots "$d/picker.html" "$R/docs/board.html?tab=overview&view=release" "$R/docs/board.html?tab=overview&view=push" "$R/docs/board.html?tab=overview&view=landed" "$d/untrusted.html" --data "$d/snap.json" 2>&1) || rc=$?
  [ "$rc" = 0 ] || fail "multi-page shots failed (exit $rc): $out"
  for f in mockup mockup-1 mockup-2 page page-1 page-2 page-3; do for w in 1280 660 390; do
    [ -s "$R.shots.d/shots/$f-$w.png" ] && grep -qxF "$R.shots.d/shots/$f-$w.png" <<<"$out" || fail "missing $f-$w.png: $out"
  done; done
  [ "$(grep -c '\.png$' <<<"$out")" = 21 ] || fail "expected 21 images (3 mockup views + 4 pages at 3 widths): $out"
  tabs=$(shotstabs "$d/cdp.log") || fail "cdp.log unreadable"
  jq -e 'length == 21
    and (.[9:12] | all(.url | test("view=release&dock=closed$")) and all(.off == null and .fetch == null and .evals == 1))
    and (.[12:15] | all(.url | test("view=push&dock=closed$")) and all(.off == null and .fetch == null and .evals == 1))
    and (.[15:18] | all(.url | test("view=landed&dock=closed$")) and all(.off == null and .fetch == null and .evals == 1))
    and (.[18:21] | all(.url | test("/page\\.html$")) and all(.off != null and .fetch != null and .evals == 0))' <<<"$tabs" >/dev/null \
    || fail "multi-page trust or URLs wrong: $tabs"
  node --max-old-space-size=4096 --input-type=module - "$d/cdp.log" "$d/snap.json" "$SRC/../.claude/scripts/__tests__" "$SRC/tests/helpers/shots-failure-snap.mjs" "$fixed_now" <<'EOF' || fail "served data.js did not render approved failure states"
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import { pathToFileURL } from 'node:url';
const [logPath, snapPath, testDir, helperPath, fixedNow] = process.argv.slice(2);
const { deliver, full } = await import(pathToFileURL(`${testDir}/dashboard-view.helpers.mjs`).href);
const { v2, shown } = await import(pathToFileURL(`${testDir}/dashboard-view.ct2-helpers.mjs`).href);
const { REL_FAILED, REL_FLAKY, PUSH_FAILED, PUSH_FLAKY } = await import(pathToFileURL(helperPath).href);
const served = fs.readFileSync(logPath, 'utf8').trim().split('\n').map(JSON.parse).filter((e) => typeof e.data === 'string');
assert.equal(served.length, 9, `expected 9 served data.js reads (3 views x 3 widths), got ${served.length}`);
for (const e of served) assert.equal(e.data, served[0].data, 'all Board views must serve the same snapshot');
const sandbox = { window: {} };
vm.runInNewContext(served[0].data, sandbox);
const snap = JSON.parse(JSON.stringify(sandbox.window.DASH));
assert.deepEqual(snap, JSON.parse(fs.readFileSync(snapPath, 'utf8')), 'served data.js must match snap.json');
assert.equal(snap.updatedAt, full(Number(fixedNow)).updatedAt, 'snapshot must use the injected Date.now() clock');
const rowsOf = (el) => [...el.querySelectorAll('.failed-file > summary')].map((s) => s.textContent);
for (const [q, id, check] of [
  ['?tab=overview&view=release', 'release', (el, w) => {
    assert.doesNotMatch(w.document.body.textContent, /Stale:/);
    assert.match(el.textContent, /Ended 5 min ago/);
    assert.match(el.textContent, /Release anyway/);
    assert.match(el.textContent, /Waits for 2 fixes/);
    assert.equal(el.querySelectorAll('.failed-fix').length, 2);
    assert.equal(el.querySelectorAll('.failed-actions .output').length, REL_FAILED.length + REL_FLAKY.length);
    const rows = rowsOf(el);
    assert.equal(rows.length, REL_FAILED.length + REL_FLAKY.length);
    for (const [file, , cases] of REL_FAILED) assert.ok(rows.some((t) => t.includes(file) && t.includes(`${cases.length} ${cases.length === 1 ? 'test fails' : 'tests fail'}`)), file);
    for (const [file, , cases] of REL_FLAKY) assert.ok(rows.some((t) => t.includes(file) && t.includes(`${cases.length} ${cases.length === 1 ? 'test' : 'tests'} flaky`)), file);
  }],
  ['?tab=overview&view=push', 'board-push', (el) => {
    assert.match(el.textContent, /6 tests failed in the last full run, and no card fixes them\./);
    assert.match(el.textContent, /Every commit in that run was already on GitHub, so Conveyor could not tell which card broke them\./);
    assert.match(el.textContent, /Main is 59 commits ahead of this run\./);
    assert.match(el.textContent, /Oldest landed 7 min ago/);
    assert.match(el.textContent, /1 d 17 h ago, 59 commits behind main/);
    assert.doesNotMatch(el.textContent, /No open fix card covers them|Fix card #/);
    assert.match(el.textContent, /Run full test suite/);
    assert.equal(el.querySelectorAll('.failed-actions .output').length, PUSH_FAILED.length + PUSH_FLAKY.length);
    const rows = rowsOf(el);
    assert.equal(rows.length, PUSH_FAILED.length + PUSH_FLAKY.length);
    for (const [file] of PUSH_FAILED) assert.ok(rows.some((t) => t.includes(file) && t.includes('1 test fails')), file);
    for (const [file, names] of PUSH_FLAKY) assert.ok(rows.some((t) => t.includes(file) && t.includes(`${names.length} ${names.length === 1 ? 'test' : 'tests'} flaky`)), file);
  }],
  ['?tab=overview&view=landed', 'landed', (el) => {
    assert.match(el.textContent, /Make the webhook test faster/);
    assert.match(el.querySelector('.landed-built')?.textContent || '', /What it built[\s\S]*The webhook test now reads only the files it checks\./);
    assert.match(el.textContent, /Save a record on GitHub/);
  }],
]) { const w = v2({ query: q }); w.clock = Number(fixedNow); deliver(w, snap); check(shown(w, id), w); }
EOF
}
