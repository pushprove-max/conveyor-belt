#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the machine tuning scan (tuning(), lib/tuning.sh): when it starts the shell probe of Node.js's compile
# cache (tn_shellncc), a new interactive $SHELL that can take up to 5 s.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The scan in a subshell, with Node.js there, an empty Claude Code settings folder and NODE_COMPILE_CACHE=<value>
# exported when one is given. The probes that start a program (curl, du, bash -ic, the shell probe) and the checks
# that read this machine's files are defined again, so only tuning()'s own order and the cache check run. The shell
# probe writes `started` to $T/$CASE/ncc.log. The metric of the scan's node-compile-cache row, in items or fine, goes
# to stdout.
tnncc() { # [<value>]
  rm -f "$T/$CASE/ncc.log"; mkdir -p "$T/$CASE/claude"
  ( unset NODE_COMPILE_CACHE; [ -z "${1-}" ] || export NODE_COMPILE_CACHE=$1
    export CLAUDE_CONFIG_DIR=$T/$CASE/claude CODEX_HOME=$T/$CASE/codex CONVEYOR_TUNING_ROOT=$T/$CASE/root
    . "$SRC/lib/portable.sh" && . "$SRC/lib/tuning.sh" || exit 1
    # tn_claude() reads claudejson() of lib/paths.sh, which conveyor.sh loads; that file sets the engine up as it loads, so its one line alone.
    eval "$(grep '^claudejson() ' "$SRC/lib/paths.sh")"
    uname() { echo Other; }
    tn_has() { [ "$1" = node ]; }
    tn_connect() { echo none; }; tn_kb() { echo 0; }
    tn_shellncc() { echo started >> "$T/$CASE/ncc.log"; echo; }
    # The barrier: tuning() starts the probe in a process substitution and the real tn_nodecache does not read its fd
    # when the cache is set, so the marker could land after the checks. Reading the fd to its end here waits for the
    # stub probe to exit, after it wrote its marker; then the real check runs.
    eval "tn_nodecache0() $(declare -f tn_nodecache | tail -n +2)"
    tn_nodecache() { [ -z "${2-}" ] || cat <&"$2" > /dev/null; tn_nodecache0 "$@"; }
    tn_telemetry() { :; }; tn_proxy() { :; }; tn_pyhooks() { :; }; tn_shellhooks() { :; }; tn_mcp() { :; }
    tn_logs() { :; }; tn_disk() { :; }; tn_git() { :; }; tn_ipv() { :; }; tn_budgets() { :; }
    tuning | jq -c '{items: [.items[] | select(.id == "node-compile-cache") | .metric], fine: [.fine[] | select(.id == "node-compile-cache") | .metric]}'
  ) 2> "$T/$CASE/tn.err"
}
# Bug it catches: the scan read NODE_COMPILE_CACHE only from Claude Code's settings before it started the shell probe,
# so a run with the value exported, and none in the settings, still waited up to 5 s on a new interactive shell. The
# scan with no value is the control: there the probe must start, else the first check proves nothing.
t_tuningnccenv() {
  local out
  out=$(tnncc "$T/$CASE/ncc") || fail "the scan with NODE_COMPILE_CACHE exported failed: $(cat "$T/$CASE/tn.err")"
  [ ! -e "$T/$CASE/ncc.log" ] || fail "with NODE_COMPILE_CACHE exported in the run and none in Claude Code's settings, the scan started the shell probe: $out"
  [ "$out" = '{"items":[],"fine":["set"]}' ] || fail "with NODE_COMPILE_CACHE exported, the scan did not report the cache as set: $out $(cat "$T/$CASE/tn.err")"
  out=$(tnncc) || fail "the scan with no NODE_COMPILE_CACHE failed: $(cat "$T/$CASE/tn.err")"
  [ "$(cat "$T/$CASE/ncc.log" 2>&1)" = started ] || fail "with no NODE_COMPILE_CACHE in the run or the settings, the scan did not start the shell probe once: $(cat "$T/$CASE/ncc.log" 2>&1): $out"
}
# Bug it catches: the default login's metadata is ~/.claude.json, not ~/.claude/.claude.json (claudejson(),
# lib/paths.sh). When the shared rule breaks, tn_claude() reads the global MCP servers of the wrong file. A second
# login's folder keeps its own .claude.json: the control, so a rule that maps every folder to ~/.claude.json fails too.
t_tuningclaudejson() {
  local h=$T/$CASE/home out d want
  mkdir -p "$h/.claude" "$T/$CASE/other"
  echo '{"mcpServers":{"home":{"command":"h"}}}' > "$h/.claude.json"
  echo '{"mcpServers":{"inside":{"command":"i"}}}' > "$h/.claude/.claude.json"
  echo '{"mcpServers":{"other":{"command":"o"}}}' > "$T/$CASE/other/.claude.json"
  for d in "$h/.claude" "$T/$CASE/other"; do
    out=$(export HOME=$h CLAUDE_CONFIG_DIR=$d TNC=$d; . "$SRC/lib/portable.sh" && . "$SRC/lib/tuning.sh" || exit 1
      eval "$(grep '^claudejson() ' "$SRC/lib/paths.sh")"
      tn_claude && printf '%s\n' "${TN_MCP[@]}") 2>&1 || fail "tn_claude with CLAUDE_CONFIG_DIR=$d failed: $out"
    case $d in "$h/.claude") want=$'home\th' ;; *) want=$'other\to' ;; esac
    [ "$out" = "$want" ] || fail "tn_claude with HOME=$h and CLAUDE_CONFIG_DIR=$d read the MCP servers '$out', want '$want'"
  done
}
