# SPDX-License-Identifier: Apache-2.0
# Per-invocation spend metering and bounded CLI runner for test actions (sourced by lib/testaction.sh).

# Parse one tasess() invocation's event file with the CLI's own reader and record a line in testactions-spend.jsonl.
taspend() { # <cli> <ev file> <model> <effort> <sec> <of>
  local cli=$1 ev=$2 model=$3 effort=$4 sec=$5 of=$6 roll run='' u=''
  case $cli in
    claude) u=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$SESSIONREAD" "$ev" 2>/dev/null | tail -n 1) ;;
    codex) roll=$(rollout "$ev"); [ -z "$roll" ] || run=$(cxtotal "$roll")
      u=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" --argjson run "${run:-null}" --argjson approvals "$(cxchecks "$roll")" "$CODEXREAD" "$ev" 2>/dev/null | tail -n 1) ;;
    opencode) u=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$OPENCODEREAD" "$ev" 2>/dev/null | tail -n 1) ;;
    antigravity) u=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$AGYREAD" "$ev" 2>/dev/null | tail -n 1) ;;
    *) return 0 ;;
  esac
  [ -n "$u" ] || u=$(jq -cn --arg m "$model" --arg e "$effort" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the session output holds no token usage"}')
  u=$(jq -c --arg cli "$cli" '.cli = $cli' <<<"$u") || return 1
  callspend testactions "$u" "$of"
}

# Run one bounded test-action CLI session in <wt> with <prompt>, streaming events to <ev>, text to <txt> (and
# optionally also to <also>, for per-wave parsing), and stderr to <err>, under <lim> seconds with loginfallback()
# retry and TERM-stop cleanup. Each invocation is metered from its own temp event file before appending to <ev>.
# Reads caller's how, TAOF, tools, pm, sb, box (for debug) and stopped; sets rc.
tasess() { # <cli> <model> <effort> <acct> <wt> <prompt> <txt> <ev> <err> <lim> [<also>]
  local cli=$1 model=$2 effort=$3 acct=$4 wt=$5 prompt=$6 txt=$7 ev=$8 err=$9 lim=${10} also=${11:-}
  local _how=${how:-} _of=${TAOF:-${how:-testaction}} _tools=${tools:-Read,Grep,Glob} _pm=${pm:-default} _sb=${sb:-read-only} _box=() _restrict=() txq=() tp='' tx txp k px='' tryev t0
  if [ "$_how" = debug ]; then _box=("${box[@]}"); else _restrict=("${CLAUDE_RESTRICT[@]}"); fi
  if [ "$cli" = antigravity ]; then txq=(jq --unbuffered -Rrn "$AGYANSWER"); else txq=(jq --unbuffered -Rrj "$TATEXT"); fi
  rc=0
  # A try whose login failed, with the proxy as the builder's fallback, runs again at once through the proxy
  # (loginfallback()): its output is read once it is all written, so each try has its own writer and spend record.
  while :; do
    tryev=$(mktemp "${ev}.try.XXXXXX") || { echo "conveyor: cannot create temp event file for $ev" >&2; rc=1; break; }
    t0=$SECONDS
    if [ -n "$also" ]; then
      exec {tx}> >(tee -a "$tryev" | "${txq[@]}" | tee -a "$also" >> "$txt"); txp=$!
    else
      exec {tx}> >(tee -a "$tryev" | "${txq[@]}" >> "$txt"); txp=$!
    fi
    ( unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN; export PATH=$CARDS/testactions/bin:$PATH
      [ -z "$px" ] || export PROXY_NOW=1
      if [[ $_how == debug && $cli == @(antigravity|opencode) ]]; then
        cd "$wt" && buildersandbox "$wt" debug && mkdir -p "$wt.briefs" && cardsettings "$wt.settings" || exit 1
        export CLAUDE_PROJECT_DIR=$wt CONVEYOR_BRIEFS=$wt.briefs
        if [ "$cli" = opencode ]; then
          ocready "$wt" >&2 && ocexec "$wt" "$lim" "$model" "$effort"
        else
          agyready "$wt" >&2 && agyexec "$lim" "$model" "$effort" --dangerously-skip-permissions
        fi
        exit 1
      fi
      case $cli in
        claude) d=$(acctenv "$acct") || { echo "$d" >&2; exit 1; }
          cd "$wt" && proxyenv && cacheenv && acctrun "$d" && exec timeout --kill-after=30 "$lim" claude -p --model "$model" --effort "$effort" --permission-mode "$_pm" \
            --tools "$_tools" --setting-sources "" "${_box[@]}" --strict-mcp-config --no-session-persistence --output-format stream-json --verbose "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" "${_restrict[@]}" ;;
        codex) cd "$wt" && codexargs && codexsb "$_sb" sandbox && exec timeout --kill-after=30 "$lim" codex exec --json "${CODEX_SB[@]}" "${CODEX_PX[@]}" -m "$model" -c "model_reasoning_effort=\"$effort\"" -c 'web_search="disabled"' \
          -c "model_auto_compact_token_limit=$CODEXCOMPACT" - ;; # the builder's auto-compact cap (lib/control.sh), as a session runs many turns
        opencode) REVIEW_TIMEOUT=$lim ocrun "$wt" "$model" "$effort" ;;
        antigravity) REVIEW_TIMEOUT=$lim agyro "$wt" "$model" "$effort" ;; # its read-only hooks file written before the worktree was made read-only (tastart())
        *) echo "unsupported CLI ${cli:-none} for test action" >&2; exit 1 ;;
      esac ) <<<"$prompt" 1>&"$tx" 2>> "$err" & tp=$!
    [ -n "$stopped" ] || { wait "$tp"; rc=$?; }
    if [ -n "$stopped" ]; then
      # timeout runs in a process group of its own, with its CLI and all the CLI started. A TERM sent again (tastop())
      # no longer cuts the wait short: the record says stopped only once the session has ended.
      trap '' TERM
      kill -TERM -- "-$tp" "$tp" 2>/dev/null
      ( sleep 10; kill -KILL -- "-$tp" "$tp" ) > /dev/null 2>&1 & k=$!
      wait "$tp" 2>/dev/null; kill "$k" 2>/dev/null; wait "$k" 2>/dev/null
    fi
    exec {tx}>&-; wait "$txp" 2>/dev/null
    if ! cat "$tryev" >> "$ev" 2>> "$err"; then
      echo "conveyor: cannot append events to $ev" >&2
    fi
    if [[ $cli == @(claude|codex|opencode|antigravity) ]]; then
      taspend "$cli" "$tryev" "$model" "$effort" "$((SECONDS - t0))" "$_of" || :
    fi
    if [ "$_how" != optimize ] && [ -z "$stopped" ] && [ -z "$px" ] && loginfallback "$rc" "$cli" "$tryev" "$err"; then
      rm -f "$tryev"
      px=1
    else
      rm -f "$tryev"
      break
    fi
  done
}
