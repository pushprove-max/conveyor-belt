#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's state hook (foreman.sh state, start-state.sh state()): its output for a session's SessionStart input,
# in a project whose Foreman is the marked session sA. The hook is called directly: only its output is under test.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_CARD CONVEYOR_LANE CLAUDE_CONFIG_DIR CLAUDE_PROJECT_DIR
export CLAUDE_PLUGIN_OPTION_boardAutoOpen=false
export CONVEYOR_FOREMAN_ASK='exit 3' # the records cannot be asked here: the start says so, and goes on
fail() { echo "FAIL [state-$CASE]: $*" >&2; exit 1; }
# fixture <case>: a project alpha (the Foreman's checkout) and this shell as the Claude Code process of session sA.
fixture() {
  T=$B/$1 CASE=$1
  export HOME=$T/home XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/xstate
  M=$T/alpha FD=$T/foreman
  export CONVEYOR_FOREMAN_DIR=$FD CONVEYOR_MAIN=$M
  mkdir -p "$HOME/.claude/sessions" "$XDG_CONFIG_HOME/conveyor" "$FD" && git init -q "$M" && mkdir -p "$M/.conveyor" \
    && jq -n '{plugin: {follow: "main"}}' > "$M/.conveyor/project.json" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && jq -cn --argjson p "$$" '{pid: $p, sessionId: "sA", startedAt: 1794650400000, kind: "interactive"}' > "$HOME/.claude/sessions/$$.json" \
    && (cd "$M" && bash "$SRC/foreman.sh" claim sA) > /dev/null || fail "the fixture was not made"
}
# input <session>: the SessionStart hook's input of that session at a startup.
input() { jq -cn --arg s "$1" '{session_id: $s, source: "startup", transcript_path: ""}'; }
state() { input "$1" | (cd "$M" && bash "$SRC/foreman.sh" state); } # <session>

# Bug caught: no test held the state hook to the Foreman session alone, so a hook that gave the saved state to every
# session passed. sB is another session of the project, started with the launcher's CONVEYOR_FOREMAN=1 all the same:
# the mark names sA, so sB gets nothing. Each session's start has ended ($FD/started), so the hook reads at once.
t_other() {
  fixture other
  local out
  printf -- '- my note\n' > "$FD/state.md"
  printf 'sB\n' > "$FD/started"
  out=$(CONVEYOR_FOREMAN=1 state sB)
  [ -z "$out" ] || fail "for input $(input sB) with CONVEYOR_FOREMAN=1, the mark naming sA, the state hook gave the saved state: $out"
  printf 'sA\n' > "$FD/started"
  out=$(state sA)
  grep -qxF -- '- my note' <<<"$out" || fail "for input $(input sA), the marked Foreman, the state hook did not give the saved state: $out"
}

# Bug caught: no test held the state hook to wait for the start hook beside it, so a hook that read state.md before the
# start archived its DONE items passed. Claude Code starts both at once: here the state hook starts first, then the
# real start hook (foreman.sh start), whose archive comes after its own start-up, so a state hook that does not wait
# reads the DONE item that the start then archives.
t_wait() {
  fixture wait
  local sp out
  printf -- '- DONE shipped the thing\n- open item\n' > "$FD/state.md"
  rm -f "$FD/started"
  state sA > "$T/state.out" & sp=$!
  input sA | (cd "$M" && bash "$SRC/foreman.sh" start) > /dev/null 2>&1
  wait "$sp" || fail "the state hook for input $(input sA) failed"
  out=$(cat "$T/state.out")
  grep -qxF -- '- open item' <<<"$out" && ! grep -qF 'shipped the thing' <<<"$out" \
    || fail "for input $(input sA), the state hook run beside the start hook did not give the state after its archive: $out"
}

cases=(other wait)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" state- "${cases[@]}" || exit 1
