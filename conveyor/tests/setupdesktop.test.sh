#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh setup desktop` (desktopbundle(), lib/setup.sh): /units for Claude Desktop's Chat tab as
# the bundle conveyor-units.mcpb in the state folder's desktop/, opened on macOS, its path printed elsewhere.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A bundle Desktop can install: a zip holding manifest.json, server.py and view.html, whose manifest names a python
# server with server.py as its entry and the project's main checkout as its one user config value. Fails with the
# bundle's file list and manifest when it is not one.
desktopcheck() { # <the command's output>
  local b=$ST/desktop/conveyor-units.mcpb names m
  names=$(python3 -I -c 'import sys, zipfile; print(" ".join(sorted(zipfile.ZipFile(sys.argv[1]).namelist())))' "$b" 2>&1) \
    && [ "$names" = 'manifest.json metrics-read.js server.py units.tsx view.html' ] || fail "setup desktop did not build a zip of manifest.json, metrics-read.js, server.py, units.tsx and view.html at $b: $names; its output: $1"
  m=$(python3 -I -c 'import sys, zipfile; print(zipfile.ZipFile(sys.argv[1]).read("manifest.json").decode())' "$b")
  # Bug it catches: a manifest with no server.mcp_config.command, which the MCPB 0.3 schema requires, passed.
  jq -e --arg r "$R" '.server.type == "python" and .server.entry_point == "server.py" and (.user_config | keys) == ["checkout"]
    and (.server.mcp_config.command | type == "string" and length > 0)
    and .user_config.checkout.default == $r and (.server.mcp_config.args | index("${user_config.checkout}") != null)' <<<"$m" >/dev/null \
    || fail "setup desktop's manifest does not parse, or is not a python server.py with a launch command and the checkout $R as its one user config value: $m"
}

# Bugs: on macOS the bundle was not built, held the wrong files, had a manifest Desktop cannot read or that points the
# server at another checkout, or was not handed to `open`, so Desktop never asked to install it.
t_setupdesktopmac() {
  setup '[]'; local mac=$T/$CASE/mac b=$T/$CASE/brew out k
  # macOS faked on Linux, as servicerenew.test.sh does: uname says Darwin and Homebrew's GNU tools are there, so
  # p_tools passes; `open` records what it was given.
  mkdir -p "$mac" "$b/bin" && printf '#!/bin/sh\necho Darwin\n' > "$mac/uname" && ln -s "$(command -v timeout)" "$b/bin/gtimeout" \
    && printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$T/$CASE/opened" > "$mac/open" && chmod +x "$mac/uname" "$mac/open" || fail "the macOS stubs were not made"
  for k in coreutils:timeout coreutils:date coreutils:stat findutils:find gnu-sed:sed grep:grep; do
    mkdir -p "$b/opt/${k%%:*}/libexec/gnubin" && ln -s "$(command -v "${k#*:}")" "$b/opt/${k%%:*}/libexec/gnubin/${k#*:}" || fail "the GNU tools were not linked"
  done
  out=$(cd "$R" && PATH=$mac:$b/bin:$PATH loop setup desktop 2>&1) || fail "setup desktop on macOS exited non-zero: $out"
  desktopcheck "$out"
  [ "$(cat "$T/$CASE/opened" 2>&1)" = "$ST/desktop/conveyor-units.mcpb" ] || fail "setup desktop on macOS did not open the bundle $ST/desktop/conveyor-units.mcpb once: open got $(cat "$T/$CASE/opened" 2>&1); its output: $out"
}

# Bugs: off macOS the bundle was not built, or its path was not printed (there is no `open` to hand it to), or a
# Linux `open` (run-mailcap's) was called.
t_setupdesktoplinux() {
  [ "$(uname -s)" = Linux ] || return 0
  setup '[]'; local out
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$T/$CASE/opened" > "$STUB/open" && chmod +x "$STUB/open" || fail "the open stub was not made"
  out=$(cd "$R" && loop setup desktop 2>&1) || fail "setup desktop on Linux exited non-zero: $out"
  desktopcheck "$out"
  grep -qF "$ST/desktop/conveyor-units.mcpb" <<<"$out" || fail "setup desktop on Linux did not print the bundle's path: $out"
  [ ! -e "$T/$CASE/opened" ] || fail "setup desktop on Linux called open: $(cat "$T/$CASE/opened")"
}

# Bug: the bundle held no units.tsx, and the server, extracted as Desktop extracts it (away from the plugin), looked
# for it only two folders up, so it never named the Board's folder and Chat always said `weekly limit not read`.
t_setupdesktoplimit() {
  [ "$(uname -s)" = Linux ] || return 0
  setup '[]'; local x=$T/$CASE/installed h=$T/$CASE/home board=$T/$CASE/board out got
  out=$(cd "$R" && loop setup desktop 2>&1) || fail "setup desktop exited non-zero: $out"
  mkdir -p "$x" "$h/.config/systemd/user" "$board" && python3 -I -m zipfile -e "$ST/desktop/conveyor-units.mcpb" "$x" || fail "the bundle $ST/desktop/conveyor-units.mcpb was not extracted"
  # The Board's job names its folder, which holds a weekly limit: 42.6% used, reset well ahead.
  printf 'Environment="CONVEYOR_DASHBOARD_DIR=%s"\n' "$board" > "$h/.config/systemd/user/dashboard.service" \
    && printf '{"limit": {"usedPct": 42.6, "resetsAt": "2999-01-01T00:00:00Z"}}\n' > "$board/limit.json" || fail "the Board's files were not written"
  got=$(cd "$x" && HOME=$h python3 -I -c 'import importlib.util, sys
s = importlib.util.spec_from_file_location("server", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.read_limit(sys.argv[2]))' "$x/server.py" "$R" 2>&1)
  [ "$got" = "{'pct': 42.6, 'resetsAt': datetime.datetime(2999, 1, 1, 0, 0, tzinfo=datetime.timezone.utc)}" ] \
    || fail "the server extracted from the bundle at $x did not read the weekly limit in $board/limit.json for the checkout $R: read_limit gave $got"
  # Bug: the bundle held no metrics-read.js, and the extracted server looked for it only in the plugin's .claude/, so
  # resources/read failed (-32603) and Desktop drew no view. Bug: the check found only the name DASH_METRICS_READ,
  # which view.html holds itself, so a view given back without the read put in also passed. The view must hold the
  # bundled metrics-read.js whole, in place of the empty marker script.
  got=$(cd "$x" && python3 -I -c 'import importlib.util, pathlib, sys
s = importlib.util.spec_from_file_location("server", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
r = m.answer({"method": "resources/read", "params": {"uri": m.URI}}, sys.argv[2])
part = pathlib.Path(sys.argv[1]).with_name("metrics-read.js").read_text(encoding="utf-8")
t = r["contents"][0]["text"] if isinstance(r, dict) else None
print(r if t is None else (bool(part.strip()) and part in t and m.VIEW_PART not in t))' "$x/server.py" "$R" 2>&1)
  [ "$got" = True ] || fail "the server extracted from the bundle at $x did not give its view with the metrics read on resources/read of ui://conveyor/units for the checkout $R: it gave $got"
}

# Bug: the manifest gave the server only PATH, so a Desktop started from the Dock (with no shell variables) looked for
# the engine under $HOME/.local/share and the host file under $HOME/.config, not under the XDG_DATA_HOME and
# XDG_CONFIG_HOME setup ran with. One that is empty or unset is left out, as server.py and units-fetch.sh then use the
# same default folders a Desktop does.
t_setupdesktopxdg() {
  setup '[]'; local h=$T/$CASE/home d=$T/$CASE/data c=$XDG_CONFIG_HOME out
  # `open` stubbed, as on macOS setup desktop hands the bundle to it (t_setupdesktopmac). HOME's .config is the
  # runner's config folder, so with XDG_CONFIG_HOME empty or unset the engine reads the same host file and state folder.
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$T/$CASE/opened" > "$STUB/open" && chmod +x "$STUB/open" \
    && mkdir -p "$h" "$c" && ln -s "$c" "$h/.config" || fail "the open stub or the HOME folder was not made"
  # <what setup ran with> <the env the manifest must give the server, a jq value of $p, $d and $c> <the setup output>
  envis() {
    local m
    m=$(python3 -I -c 'import sys, zipfile; print(zipfile.ZipFile(sys.argv[1]).read("manifest.json").decode())' "$ST/desktop/conveyor-units.mcpb" | jq -c '.server.mcp_config.env')
    jq -e --arg p "$PATH" --arg d "$d" --arg c "$c" ". == $2" <<<"$m" >/dev/null || fail "setup desktop with $1 did not give the server the env $2: env $m; its output: $3"
  }
  out=$(cd "$R" && XDG_DATA_HOME=$d loop setup desktop 2>&1) || fail "setup desktop with XDG_DATA_HOME=$d XDG_CONFIG_HOME=$c exited non-zero: $out"
  envis "XDG_DATA_HOME=$d XDG_CONFIG_HOME=$c" '{PATH: $p, XDG_DATA_HOME: $d, XDG_CONFIG_HOME: $c}' "$out"
  out=$(cd "$R" && XDG_DATA_HOME='' loop setup desktop 2>&1) || fail "setup desktop with XDG_DATA_HOME='' XDG_CONFIG_HOME=$c exited non-zero: $out"
  envis "XDG_DATA_HOME='' XDG_CONFIG_HOME=$c" '{PATH: $p, XDG_CONFIG_HOME: $c}' "$out"
  out=$(cd "$R" && HOME=$h XDG_DATA_HOME=$d XDG_CONFIG_HOME='' loop setup desktop 2>&1) || fail "setup desktop with HOME=$h XDG_DATA_HOME=$d XDG_CONFIG_HOME='' exited non-zero: $out"
  envis "HOME=$h XDG_DATA_HOME=$d XDG_CONFIG_HOME=''" '{PATH: $p, XDG_DATA_HOME: $d}' "$out"
  out=$(cd "$R" && unset XDG_DATA_HOME XDG_CONFIG_HOME && HOME=$h loop setup desktop 2>&1) || fail "setup desktop with HOME=$h and XDG_DATA_HOME and XDG_CONFIG_HOME unset exited non-zero: $out"
  envis "HOME=$h and XDG_DATA_HOME and XDG_CONFIG_HOME unset" '{PATH: $p}' "$out"
}
