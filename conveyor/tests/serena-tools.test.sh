#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: shared validated Serena tool lists (data/serena-tools.json), fail-closed loading in lib/serena.sh and
# codex/guard.mjs, and bundling in closure.sh and card copies (codecache() / noengine() in lib/install.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serena.sh"

# Bug caught: SERENAREAD and SERENAWRITE diverged from data/serena-tools.json or lib/serena.sh failed to load them when
# sourced directly without HERE/CODE set.
t_serenatoolsjson() {
  local want_r want_w got_r got_w
  jq -e 'type == "object" and (keys_unsorted | sort) == ["SERENAREAD", "SERENAWRITE"]
    and (.SERENAREAD | type == "array" and length > 0 and length == (unique | length) and all(type == "string" and test("\\A[a-z_]+\\z")))
    and (.SERENAWRITE | type == "array" and length > 0 and length == (unique | length) and all(type == "string" and test("\\A[a-z_]+\\z")))
    and ([.SERENAREAD[] as $r | select(.SERENAWRITE | index($r))] | length == 0)' "$SRC/data/serena-tools.json" >/dev/null \
    || fail "conveyor/data/serena-tools.json does not hold nonempty unique disjoint [a-z_]+ arrays"
  want_r=$(jq -cr '.SERENAREAD' "$SRC/data/serena-tools.json")
  want_w=$(jq -cr '.SERENAWRITE' "$SRC/data/serena-tools.json")
  got_r=$(unset HERE CODE; . "$SRC/lib/serena.sh"; jq -cn '$ARGS.positional' --args "${SERENAREAD[@]}")
  got_w=$(unset HERE CODE; . "$SRC/lib/serena.sh"; jq -cn '$ARGS.positional' --args "${SERENAWRITE[@]}")
  [ "$got_r" = "$want_r" ] && [ "$got_w" = "$want_w" ] \
    || fail "lib/serena.sh loaded ($got_r / $got_w), want ($want_r / $want_w)"
}

# Bug caught: missing, unreadable, malformed, wrong-shape, empty, duplicate, overlapping, or invalid-name Serena JSON
# emitted an empty tool restriction (enabled_tools=[], enabledTools=[], empty SERENA_NO) or allowed MCP calls in Codex.
# Also catches any remaining regex scraping of lib/serena.sh by running codex/guard.mjs without lib/serena.sh present.
t_serenafailclosed() {
  local d=$T/$CASE e w c label mode body want err out rc
  command -v node >/dev/null || fail "node is needed to run codex/guard.mjs"
  serenacase '["build", "review"]' serena
  e=$d/eng; w=$T/$CASE/cards/c7-7; mkdir -p "$e/data" "$e/lib"
  cp -R "$SRC/codex" "$SRC/opencode" "$e/" && cp "$SRC/lib/guardfail.sh" "$e/lib/" && cp "$SRC/data/serena-tools.json" "$e/data/" && echo '{}' > "$d/s.json" || fail "cannot copy guard fixture"
  # No lib/serena.sh in $e/lib/: proves codex/guard.mjs allows SERENAREAD strictly from data/serena-tools.json.
  rc=0; jq -cn --arg d "$d" '{session_id:"s1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"mcp__serena__find_symbol",tool_input:{}}' \
    | node "$e/codex/guard.mjs" "$d/s.json" "$d" >/dev/null 2>"$d/err" || rc=$?
  [ "$rc" = 0 ] || fail "codex/guard.mjs failed without lib/serena.sh present (rc=$rc): $(cat "$d/err")"
  fx_in "$SERENAWT"; [ "$RC" = 0 ] || fail "cannot make worktree (rc=$RC): $(cat "$T/$CASE/run.out")"
  mkdir -p "$d/code/data" && cp "$SRC/data/serena-tools.json" "$d/code/data/"
  # One row per invalid case: <label>|<mode: rm|chmod0|write>|<body or empty>|<substring expected in guard.mjs stderr>
  local cases=(
    'missing|rm||cannot be read (ENOENT)'
    'unreadable|chmod0|{"SERENAREAD":["find_symbol"],"SERENAWRITE":["rename_symbol"]}|cannot be read (EACCES)'
    'malformed|write|{bad|is not valid JSON'
    'trailing|write|{"SERENAREAD":["find_symbol"],"SERENAWRITE":["rename_symbol"]}{"SERENAREAD":["a"],"SERENAWRITE":["b"]}|is not valid JSON'
    'nonobject|write|["find_symbol"]|must be a JSON object'
    'missingkey|write|{"SERENAREAD":["find_symbol"]}|must contain only SERENAREAD and SERENAWRITE'
    'extrakey|write|{"SERENAREAD":["find_symbol"],"SERENAWRITE":["rename_symbol"],"EXTRA":[]}|must contain only SERENAREAD and SERENAWRITE'
    'emptyread|write|{"SERENAREAD":[],"SERENAWRITE":["rename_symbol"]}|SERENAREAD in '
    'emptywrite|write|{"SERENAREAD":["find_symbol"],"SERENAWRITE":[]}|SERENAWRITE in '
    'dupread|write|{"SERENAREAD":["find_symbol","find_symbol"],"SERENAWRITE":["rename_symbol"]}|SERENAREAD[1]'
    'dupwrite|write|{"SERENAREAD":["find_symbol"],"SERENAWRITE":["rename_symbol","rename_symbol"]}|SERENAWRITE[1]'
    'overlap|write|{"SERENAREAD":["find_symbol"],"SERENAWRITE":["find_symbol"]}|both SERENAREAD and SERENAWRITE'
    'badname|write|{"SERENAREAD":["Find-Symbol"],"SERENAWRITE":["rename_symbol"]}|SERENAREAD[0]'
    'newline|write|{"SERENAREAD":["find_symbol\n"],"SERENAWRITE":["rename_symbol"]}|SERENAREAD[0]'
  )
  for c in "${cases[@]}"; do
    IFS='|' read -r label mode body want <<<"$c"
    for f in "$e/data/serena-tools.json" "$d/code/data/serena-tools.json"; do
      [ ! -e "$f" ] || chmod 600 "$f"
      rm -f "$f"
      case $mode in
        rm) ;;
        chmod0) printf '%s\n' "$body" > "$f" && chmod 000 "$f" ;;
        write) printf '%s\n' "$body" > "$f" ;;
      esac
    done
    # codex/guard.mjs refuses MCP calls with exit 2 and leaves non-MCP calls (update_plan) allowed.
    rc=0; jq -cn --arg d "$d" '{session_id:"s1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"mcp__serena__find_symbol",tool_input:{}}' \
      | node "$e/codex/guard.mjs" "$d/s.json" "$d" >/dev/null 2>"$d/err" || rc=$?
    err=$(cat "$d/err")
    [ "$rc" = 2 ] && grep -qF "$want" <<<"$err" \
      || fail "codex/guard.mjs [$label] rc=$rc did not match [$want]: $err"
    rc=0; jq -cn --arg d "$d" '{session_id:"s1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"update_plan",tool_input:{plan:[]}}' \
      | node "$e/codex/guard.mjs" "$d/s.json" "$d" >/dev/null 2>"$d/err" || rc=$?
    [ "$rc" = 0 ] || fail "codex/guard.mjs [$label] refused non-MCP update_plan (rc=$rc): $(cat "$d/err")"
    # lib/serena.sh has serenarule() retired (#4597): serenaargs clears stale state and returns early without reading
    # data/serena-tools.json (ERR=0), writing no MCP or agy config for any role/agent.
    fx_in "CODE='$d/code'
      for pair in 'build claude' 'review claude' 'build codex' 'review antigravity'; do
        read -r role agent <<<\"\$pair\"
        SERENA_A=(stale) SERENA_NO=stale SERENA_SAY=stale
        echo stale > '$w.mcp.json'
        serenaargs '$w' \"\$role\" \"\$agent\" 2>'$d/serr'
        echo \"\$role:\$agent|A=\${#SERENA_A[@]}|NO=\$SERENA_NO|SAY=\$SERENA_SAY|MCP=\$([ -e '$w.mcp.json' ] && echo yes || echo no)|AGY=\$([ -e '$w/.agents/mcp_config.json' ] && echo yes || echo no)|ERR=\$(grep -c 'Serena tool list is invalid' '$d/serr')\"
      done"
    out=$(cat "$T/$CASE/run.out")
    for f in "$e/data/serena-tools.json" "$d/code/data/serena-tools.json"; do [ ! -e "$f" ] || chmod 600 "$f"; done
    for pair in 'build:claude' 'review:claude' 'build:codex' 'review:antigravity'; do
      grep -qxF "$pair|A=0|NO=|SAY=|MCP=no|AGY=no|ERR=0" <<<"$out" \
        || fail "serenaargs [$label] [$pair] did not stay disabled after retirement (rc=$RC): $out"
    done
  done
}

# Bug caught: closure.sh, codecache(), or noengine() omitted conveyor/data/serena-tools.json, so installs or card
# copies would run without the shared tool list or skip restarting on a change to it.
t_serenaclosure() {
  local c=$T/$CASE/co o=$T/$CASE/out commit1 commit2 cached
  mkdir -p "$c"
  ( cd "$SRC/.." && bash conveyor/tools/closure.sh | tar -cf - -T - ) | tar -C "$c" -xf - || fail "cannot copy the release set"
  mkdir -p "$c/conveyor/data"
  cp "$SRC/data/serena-tools.json" "$c/conveyor/data/serena-tools.json" \
    && cp "$SRC/lib/serena.sh" "$c/conveyor/lib/serena.sh" \
    && cp "$SRC/codex/guard.mjs" "$c/conveyor/codex/guard.mjs" \
    && git -C "$c" init -q && git -C "$c" add -A && git -C "$c" commit -qm base || fail "cannot init temp repo"
  commit1=$(git -C "$c" rev-parse HEAD)
  for args in "" "--from conveyor/codex/guard.mjs" "--from conveyor/lib/serena.sh"; do
    # shellcheck disable=SC2086 # $args is empty or two literal words above
    bash "$c/conveyor/tools/closure.sh" $args "$c" > "$o" || fail "closure.sh $args failed"
    grep -qxF 'conveyor/data/serena-tools.json' "$o" || fail "closure.sh $args omitted conveyor/data/serena-tools.json"
  done
  cached=$(CONVEYOR_MAIN="$c" bash -c 'HERE=$1; . "$1/lib/portable.sh" && . "$1/lib/paths.sh" && . "$1/lib/install.sh" && codecache "$2" "$3"' _ "$SRC" "$commit1" "$c") || fail "codecache failed"
  [ -f "$cached/data/serena-tools.json" ] || fail "codecache copy omitted data/serena-tools.json"
  case $cached in "$c"/*) fail "codecache wrote inside the checkout: $cached" ;; esac
  jq '.SERENAREAD += ["extra_tool"]' "$c/conveyor/data/serena-tools.json" > "$c/conveyor/data/serena-tools.json.new" \
    && mv "$c/conveyor/data/serena-tools.json.new" "$c/conveyor/data/serena-tools.json" \
    && git -C "$c" commit -qam bump || fail "cannot commit data change"
  commit2=$(git -C "$c" rev-parse HEAD)
  ! bash -c '. "$1/lib/install.sh" && noengine "$2" "$3" "$4"' _ "$SRC" "$c" "$commit1" "$commit2" \
    || fail "noengine() ignored a change to conveyor/data/serena-tools.json"
}
