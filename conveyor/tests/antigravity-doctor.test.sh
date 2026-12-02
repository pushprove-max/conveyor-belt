#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: while a seat runs on antigravity, doctor warns about agy's global MCP servers, hooks and plugins
# (agyglobal(), lib/agy.sh). These cases sit apart from antigravity-opt.test.sh, which is at its size limit.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"

# Bugs: doctor's check of agy's global config (agyglobal(), lib/agy.sh) named a disabled MCP server, missed an enabled
# one beside a disabled one, read a mcp_config.json of a shape it does not know as one with no servers, or missed a
# global hooks.json or plugins/ folder. Each home: its name, a tab and its ~/.gemini/config/mcp_config.json (-: none).
t_agyglobal() {
  local h=$T/$CASE/homes n j
  setup '[]'
  while IFS=$'\t' read -r n j; do
    mkdir -p "$h/$n/.gemini/config" && { [ "$j" = - ] || printf '%s' "$j" > "$h/$n/.gemini/config/mcp_config.json"; } || fail "the home $n was not made"
  done <<'EOF'
none	-
two	{"mcpServers": {"a": {"command": "x"}, "b": {"command": "y", "disabled": true}, "c": {"command": "z", "disabled": false}}}
off	{"mcpServers": {"b": {"command": "y", "disabled": true}}}
empty	{}
list	[1]
said	{"mcpServers": {"a": {"command": "x", "disabled": "yes"}}}
blank
EOF
  mkdir -p "$h/all/.gemini/config/plugins" && echo '{}' > "$h/all/.gemini/config/hooks.json" || fail "the home all was not made"
  fx_in "for n in none two off empty list said blank all; do echo \"[\$n]\"; HOME='$h'/\$n agyglobal; done"
  diff - "$T/$CASE/run.out" <<EOF || fail "agyglobal over the homes none, two, off, empty, list, said, blank and all: the warnings above (< expected, > printed) differ"
[none]
[two]
warning: antigravity (agy) loads the MCP servers a, c of $h/two/.gemini/config/mcp_config.json into every session Conveyor starts; fix: set "disabled": true for each one, or move the file away
[off]
[empty]
[list]
warning: antigravity (agy) reads $h/list/.gemini/config/mcp_config.json, which is not JSON in the shape {"mcpServers": {<name>: {...}}}, so its MCP servers were not checked; fix: correct the file, or move it away
[said]
warning: antigravity (agy) reads $h/said/.gemini/config/mcp_config.json, which is not JSON in the shape {"mcpServers": {<name>: {...}}}, so its MCP servers were not checked; fix: correct the file, or move it away
[blank]
warning: antigravity (agy) reads $h/blank/.gemini/config/mcp_config.json, which is not JSON in the shape {"mcpServers": {<name>: {...}}}, so its MCP servers were not checked; fix: correct the file, or move it away
[all]
warning: antigravity (agy) runs the hooks of $h/all/.gemini/config/hooks.json in every session Conveyor starts, beside the card guards; fix: move the file away
warning: antigravity (agy) loads the plugins of $h/all/.gemini/config/plugins/ into every session Conveyor starts; fix: move the folder away
EOF
}

# Bugs: doctor did not warn about agy's global MCP servers, hooks and plugins with the builder on antigravity, warned
# about them on a project whose seats do not use agy, failed on them (they are warnings), or skipped them while agy
# was not on PATH. Three doctor runs: which seats doctor reads, and its exit, are the behaviour.
t_agyglobaldoctor() {
  local X out b=$T/$CASE/agybin g=$T/$CASE/home/.gemini/config; doctordone
  # stub: agy is not installed where the tests run; this one lists one model and answers the sign-in check
  mkdir -p "$b" "$g/plugins" && printf '%s\n' '#!/bin/sh' '[ "$1" != models ] || { echo "gem-1  Gem 1"; exit 0; }' 'echo "{}"' > "$b/agy" && chmod +x "$b/agy" \
    && echo '{"mcpServers": {"a": {"command": "x"}}}' > "$g/mcp_config.json" && echo '{}' > "$g/hooks.json" || fail "the agy stub or the global config was not made"
  # HOME: the case's own, with the global config above, so no ~/.gemini of the machine's is read.
  out=$(cd "$S" && HOME=$T/$CASE/home PATH=$b:$PATH bash "$X" doctor 2>&1) || fail "doctor failed with no seat on antigravity and agy's global config in $g: $out"
  ! grep -qF "$g/" <<<"$out" || fail "doctor with no seat on antigravity warned about agy's global config in $g: $out"
  (cd "$S" && CONVEYOR_MAIN=$S PATH=$b:$PATH bash "$X" control model antigravity gem-1 >/dev/null 2>&1) || fail "control model antigravity gem-1 failed"
  out=$(cd "$S" && HOME=$T/$CASE/home PATH=$b:$PATH bash "$X" doctor 2>&1) || fail "doctor failed on the warnings about agy's global config in $g, with the builder on antigravity (control model antigravity gem-1) and agy signed in: $out"
  grep -qF "warning: antigravity (agy) loads the MCP servers a of $g/mcp_config.json" <<<"$out" && grep -qF "the hooks of $g/hooks.json" <<<"$out" \
    && grep -qF "the plugins of $g/plugins/" <<<"$out" || fail "doctor with the builder on antigravity (control model antigravity gem-1) did not warn about each of $g/mcp_config.json, hooks.json and plugins/: $out"
  # agy not on PATH (a reinstall): the seat stays on antigravity, so the global config is still named.
  out=$(cd "$S" && HOME=$T/$CASE/home PATH=$(without agy) bash "$X" doctor 2>&1)
  grep -qF "the hooks of $g/hooks.json" <<<"$out" || fail "doctor with the builder on antigravity and agy not on PATH did not warn about $g/hooks.json: $out"
}
