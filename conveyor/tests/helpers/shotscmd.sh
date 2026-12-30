# SPDX-License-Identifier: Apache-2.0
# Helpers for shotscmd.test.sh that do not invoke the shots command (kept apart so the case file stays within 600 lines
# and .conveyor/no-browser-tests.sh stays satisfied).

# The stub browser at <program path>, and in <case folder> the mockup (mock.html, with a script payload) and an
# other.html beside it: see shotsstubrun.
shotsstub() { # <case folder> <program path>
  local d=$1
  mkdir -p "${2%/*}" && printf '<html><body onload="x()"><h1>Plan</h1><script>alert(1)</script></body></html>' > "$d/mock.html" \
    && printf '<p>other</p>\n' > "$d/other.html" || fail "the case's pages"
  # stub: a DevTools endpoint in place of the browser, which no test may start (see shotscmd.test.sh).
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
