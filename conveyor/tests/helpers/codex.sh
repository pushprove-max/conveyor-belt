# SPDX-License-Identifier: Apache-2.0
# Case helpers of codex.test.sh: the builder seat on Codex, with a stub `codex`.
. "$(dirname "${BASH_SOURCE[0]}")/opencode.sh" # seedclis()

# A Codex home of the case's own whose config.toml, with <toml> given, holds it (none without); and a codex on PATH
# that keeps the arguments of its last call, one a line, in $STUB/mcp-args, then runs the shared stub.
mcpsetup() { # [toml]
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/bin" "$T/$CASE/cards"
  export CODEX_HOME=$T/$CASE/mcp-home XDG_DATA_HOME=$T/$CASE/data; mkdir -p "$CODEX_HOME"; [ -z "${1:-}" ] || printf '%s\n' "$1" > "$CODEX_HOME/config.toml"
  # stub: the shared stub reads and drops its arguments; this one keeps them for the case
  printf '%s\n' '#!/usr/bin/env bash' 'echo "$CODEX_HOME" > "$STUB/mcp-home"' 'printf "%s\n" "$@" > "$STUB/mcp-args"' 'exec "$STUB/codex" "$@"' > "$T/$CASE/bin/codex"
  chmod +x "$T/$CASE/bin/codex"; export PATH=$T/$CASE/bin:$PATH
}
# As mcpsetup, with a codex on PATH that, as a Codex of today does, lists --ignore-user-config and --ignore-rules in its
# exec --help and prints $STUB/features as its `features list`; each call of those two adds a line to $STUB/caps-calls.
# Its features list fails when $CODEX_HOME has a config.toml, as Codex's does on one it cannot load.
isosetup() { # [toml]
  mcpsetup "${1:-}"
  local s=('#!/usr/bin/env bash' 'case "${1:-} ${2:-}" in'
    '  "exec --help") echo help >> "$STUB/caps-calls"; printf "      %s\n" --dangerously-bypass-hook-trust --ignore-user-config --ignore-rules; exit 0 ;;'
    '  "features list") echo features >> "$STUB/caps-calls"; [ ! -e "$CODEX_HOME/config.toml" ] || { echo "error loading config.toml" >&2; exit 1; }; cat "$STUB/features"; exit 0 ;;'
    'esac' 'echo "$CODEX_HOME" > "$STUB/mcp-home"' 'printf "%s\n" "$@" > "$STUB/mcp-args"' 'exec "$STUB/codex" "$@"')
  # stub: the shared stub's exec --help is an older Codex's, with neither option, and it has no features list
  printf '%s\n' "${s[@]}" > "$T/$CASE/bin/codex"
}

# One issue, #7, its builder the Codex model cx-1, its review a GO, a
# Codex home of the case's own, and a stub `codex`: a review (-o) runs as lib.sh's stub does; `exec --help` names
# --dangerously-bypass-hook-trust unless $STUB/cx-old is there, and then goes on long, as Codex's does (a check that
# stops reading at the flag must not read the help it cut short as a Codex without hooks); a session keeps its arguments one a line (cx-args),
# its folder (cx-pwd) and the prompt it was given on stdin (cx-brief), then runs $STUB/cx-cmd.
cxsetup() {
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"
  export CODEX_HOME=$T/$CASE/codex-home XDG_DATA_HOME=$T/$CASE/data
  export CXTESTHOME=$XDG_DATA_HOME/conveyor/codex
  mkdir -p "$CODEX_HOME/sessions/2026"
  echo first > "$CODEX_HOME/auth.json"
  touch "$CODEX_HOME/AGENTS.md" "$CODEX_HOME/hooks.json"
  seatset model cx-1 codex
  mv "$STUB/codex" "$STUB/codex-review"
  # stub: no real Codex runs in a case; this one keeps what each session was given and runs the case's $STUB/cx-cmd
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
case " $* " in *" -o "*) exec "$STUB/codex-review" "$@" ;; esac
[ "$1" != --version ] || { echo 'codex-cli 0.167.0'; exit 0; }
[ "$1" != debug ] || exit 1 # `codex debug models` (the host's report, read before the seat starts) is no session: it lists none
[ "$1 $2" != "exec --help" ] || { [ -e "$STUB/cx-old" ] || echo '      --dangerously-bypass-hook-trust'; seq -f '      --option-%g' 20000; exit 0; }
unset CXTESTHOME
printf '%s\n' "$@" > "$STUB/cx-args"; pwd > "$STUB/cx-pwd"; cat > "$STUB/cx-brief"; . "$STUB/cx-cmd"
EOF
  chmod +x "$STUB/codex"; seedclis
}
# The opening of a Codex stream, and the session file Codex keeps for it under its home, holding a running total.
cxstart() { # <thread id> <input> <cached> <output>
  mkdir -p "$CODEX_HOME/sessions/2026" || return 1
  echo "{\"type\":\"thread.started\",\"thread_id\":\"$1\"}"
  echo '{"type":"item.completed","item":{"id":"item_0","type":"error","message":"`--dangerously-bypass-hook-trust` is enabled."}}'
  echo '{"type":"turn.started"}'
  echo "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":$2,\"cached_input_tokens\":$3,\"output_tokens\":$4}}}}" \
    > "$(cxrollof "$1")"
}
# A Codex session's file of thread <id> (cxstart()) under the case's Codex home.
cxrollof() { echo "${CXTESTHOME:-$CODEX_HOME}/sessions/2026/rollout-2026-01-01T00-00-00-$1.jsonl"; } # <thread id>
# Issue 2165: a Codex fix resumes the card's last Codex session while it is warm (fixresume(), lib/claudelast.sh). Card
# c7's worktree; its Codex build session runs alone (session1()), on thread th-1, its last request's context 5000 in
# the session file Codex keeps (the turn's whole input, 9000, is not its context), and writes <worktree>.claudelast;
# <change> (shell, cl <jq filter> edits that file, and it may define fixrun, the fix's call) runs; then a review fix
# session runs. Each codex call's arguments are
# a line of $STUB/cx-calls; a fresh call's thread is th-<its line>, a resumed call's the one it resumes, after it runs
# $STUB/cx-resume first when there is one. The fix's fields are in $T/$CASE/fix; the record after it in $T/$CASE/rec.
cxwarm() { # <change>
  cxroundsetup
  # shellcheck disable=SC2016 # expanded in the codex stub
  printf '%s\n' 'echo "$*" >> "$STUB/cx-calls"; id=th-$(wc -l < "$STUB/cx-calls")' \
    'echo "$CODEX_HOME $(cat "$CODEX_HOME/auth.json")" >> "$STUB/cx-homes"' \
    'case " $* " in *" resume "*) [ ! -e "$STUB/cx-resume" ] || . "$STUB/cx-resume"; id=$*; id=${id#* resume }; id=${id%% *} ;; esac' \
    'cxstart "$id" 9000 4000 90' \
    'echo "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"last_token_usage\":{\"input_tokens\":5000}}}}" >> "$(cxrollof "$id")"' \
    'echo "{\"type\":\"item.completed\",\"item\":{\"id\":\"item_1\",\"type\":\"agent_message\",\"text\":\"done\"}}"' \
    'echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":9000,\"cached_input_tokens\":4000,\"output_tokens\":90}}"' > "$STUB/cx-cmd"
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" || exit 3
    cl() { jq -c "$1" "$w.claudelast" > "$w.cl.new" && mv "$w.cl.new" "$w.claudelast"; }
    fixrun() { session1 "$@"; }
    session1 "$w" brief build > /dev/null || exit 4
    jq -c "{id, agent, model, ctx, step, end: (.end | type)}" "$w.claudelast" > "$T/$CASE/build" || exit 5
    '"$1"'
    fixrun "$w" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6
    cp "$w.claudelast" "$T/$CASE/rec" 2>/dev/null; :'
  [ "$RC" = 0 ] || fail "cxwarm '$1': the build or the fix exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/build")" = '{"id":"th-1","agent":"codex","model":"cx-1","ctx":5000,"step":"build","end":"number"}' ] \
    || fail "the Codex build's <worktree>.claudelast does not name its thread, agent, model, last request's context and end: $(cat "$T/$CASE/build")"
}
cxroundsetup() {
  cxsetup
  G=$STUB sandboxstubs
  export -f cxstart cxrollof
  mkdir -p "$T/$CASE/cards"
}
# A warm Codex fix's base: cxwarm, the build's session file then ending in a running total of 9100 in (4000 cached) and
# 95 out, which the real session1() saves for the resumed fix try in <worktree>.out.cxbase (cxbase(), lib/codexcount.sh;
# session1() leaves it, as session() removes it). Fails when that file is not that total of th-1's session file. Sets
# CXW (card c7's worktree) and CXROLL (th-1's session file), which the fix's own count has since replaced.
cxwarmbase() {
  cxwarm 'echo "{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":9100,\"cached_input_tokens\":4000,\"output_tokens\":95}}}}" >> "$(cxrollof th-1)"'
  CXW=$T/$CASE/cards/c7 CXROLL=$(cxrollof th-1)
  [ "$(jq -c . "$CXW.out.cxbase" 2>&1)" = "$(jq -cn --arg f "$CXROLL" '{id: "th-1", file: $f, total: {input_tokens: 9100, cached_input_tokens: 4000, output_tokens: 95}}')" ] \
    || fail "session1() did not save the build's running total (9100 in, 4000 cached, 95 out, of $CXROLL) for the resumed fix: $(cat "$CXW.out.cxbase" 2>&1)"
}
# cxhooks <the hooks.PreToolUse=<value> argument Codex was given>: its one TOML value, read as Codex parses it, as compact JSON.
cxhooks() { python3 -I -c 'import sys, tomllib, json; print(json.dumps(tomllib.loads("h = " + sys.argv[1].split("=", 1)[1])["h"]))' "$1" | jq -c .; }
# How a Codex build is confined: by the builder's bwrap on Linux, by Codex's own sandbox elsewhere.
# shellcheck disable=SC2034 # read by the test files that source this
if [[ $OSTYPE == linux* ]]; then CXSBARGS=(--dangerously-bypass-approvals-and-sandbox); else CXSBARGS=(-s workspace-write -c 'approvals_reviewer="auto_review"'); fi
