# SPDX-License-Identifier: Apache-2.0
# Per-invocation spend metering and bounded CLI runner for test actions (sourced by lib/testaction.sh).

# Read one event file into compact step usage JSON using the CLI's own reader.
# In live mode, OpenCode passes liveCost=true to opencoderead.jq so finished step costs stay visible while a step is open.
tausage_read() { # <cli> <ev file> <model> <effort> <sec> [roll file] [mode: live|final]
  local cli=$1 ev=$2 model=$3 effort=$4 sec=$5 roll=${6:-} mode=${7:-final} run='' u='' oc_live=false
  case $cli in
    claude) u=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$SESSIONREAD" "$ev" 2>/dev/null | tail -n 1) ;;
    codex) [ -n "$roll" ] || roll=$(rollout "$ev"); [ -z "$roll" ] || run=$(cxtotal "$roll")
      u=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" --argjson run "${run:-null}" --argjson approvals "$(cxchecks "$roll")" "$CODEXREAD" "$ev" 2>/dev/null | tail -n 1) ;;
    opencode) [ "$mode" != live ] || oc_live=true
      u=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" --argjson liveCost "$oc_live" "$OPENCODEREAD" "$ev" 2>/dev/null | tail -n 1) ;;
    antigravity) u=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$AGYREAD" "$ev" 2>/dev/null | tail -n 1) ;;
    *) return 0 ;;
  esac
  [ -n "$u" ] || u=$(jq -cn --arg m "$model" --arg e "$effort" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the session output holds no token usage"}')
  jq -c --arg cli "$cli" '.cli = $cli' <<<"$u"
}

# Persist one compact attempt update (inflight or final) to $TESTACTS/<run_id>.usage.
tausage_put() { # <run_id> <attempt_id> <state: inflight|final> <cli> <model> <effort> <sec> <of> <step json> [action] [project] [ev path] [ev size] [roll path] [roll size]
  local rid=$1 aid=$2 st=$3 cli=$4 model=$5 effort=$6 sec=$7 of=$8 u=${9:-'{}'} act=${10:-} proj=${11:-${REPO:-}} evp=${12:-} evsz=${13:-} rollp=${14:-} rollsz=${15:-} cxacct=${CXACCT:-} body
  [[ $rid =~ ^[0-9a-f]{12}$ ]] && [ -n "${TESTACTS:-}" ] && [ -n "$aid" ] || return 0
  [ -n "$u" ] || u='{}'
  evsz=${evsz%% *}; rollsz=${rollsz%% *}
  [[ $evsz =~ ^[0-9]+$ ]] || evsz=null
  [[ $rollsz =~ ^[0-9]+$ ]] || rollsz=null
  body=$(jq -cn --arg aid "$aid" --arg st "$st" --arg cli "$cli" --arg m "$model" --arg e "$effort" \
    --argjson s "$sec" --arg of "$of" --arg act "$act" --arg proj "$proj" \
    --arg evp "$evp" --argjson evsz "$evsz" --arg rollp "$rollp" --argjson rollsz "$rollsz" --arg cxacct "$cxacct" --argjson u "$u" \
    '{attemptId: $aid, state: $st,
      cli: ($u.cli // $cli), model: (($u.model | strings | select(. != "")) // $m),
      effort: ($u.effort // $e), of: ($u.of // $of),
      sec: ($u.sec // $s), time: $u.time, usage: $u.usage, tokens: $u.tokens,
      stats: $u.stats, unread: $u.unread, alsoUsed: $u.alsoUsed,
      liveCostPartial: ($u.liveCostPartial == true),
      ok: (if ($u.ok | type) == "boolean" then $u.ok else null end),
      causeKind: (if ($u.causeKind | type) == "string" then $u.causeKind else null end),
      action: (if $act != "" then $act else null end),
      project: (if $proj != "" then $proj else null end),
      liveSource: (if $st == "inflight" and $evp != "" then
        ({evPath: $evp, evSize: $evsz}
          + (if $rollp != "" then {rollPath: $rollp, rollSize: $rollsz} else {} end)
          + (if $cli == "codex" and $cxacct != "" then {cxAcct: $cxacct} else {} end))
        else null end)} | del(.[] | nulls)') || return 1
  PYTHONPATH="$CODE" python3 -S -m pylib.snapshot.auditcost update "$TESTACTS" "$rid" <<<"$body" \
    || { echo "conveyor: cannot update audit usage snapshot $TESTACTS/$rid.usage" >&2; return 1; }
}

# Parse one tasess() invocation's event file with the CLI's own reader and record a line in testactions-spend.jsonl.
taspend() { # <cli> <ev file> <model> <effort> <sec> <of> [<run id> <attempt id> <action>]
  local cli=$1 ev=$2 model=$3 effort=$4 sec=$5 of=$6 rid=${7:-${TARUN_ID:-}} aid=${8:-${TAATTEMPT:-}} act=${9:-${TAACTION:-}} roll u='' snap_u='' lcost='' cs_rc=0 CALLSPEND_STEP='' CALLSPEND_USD=''
  case $cli in
    claude|codex|opencode|antigravity) ;;
    *) return 0 ;;
  esac
  [ "$cli" != codex ] || roll=$(rollout "$ev")
  u=$(tausage_read "$cli" "$ev" "$model" "$effort" "$sec" "${roll:-}" final) || return 1
  callspend testactions "$u" "$of" || cs_rc=$?
  if [[ $rid =~ ^[0-9a-f]{12}$ ]] && [ -n "${TESTACTS:-}" ] && [ -n "$aid" ]; then
    snap_u=${CALLSPEND_STEP:-$u}
    if [ -n "$snap_u" ]; then
      snap_u=$(jq -c --argjson raw "$u" '(if ($raw.ok | type) == "boolean" then .ok = $raw.ok else . end) | (if ($raw.causeKind | type) == "string" then .causeKind = $raw.causeKind else . end)' <<<"$snap_u" 2>/dev/null) || :
    fi
    if [ "$cli" = opencode ] && [ -n "$snap_u" ] && jq -e '(.usage | type) == "object" and (.usage.cost == null)' <<<"$snap_u" >/dev/null 2>&1; then
      lcost=$(tausage_read opencode "$ev" "$model" "$effort" "$sec" "" live | jq -ce 'select(.liveCostPartial == true and (.usage.cost | type) == "number") | .usage.cost' 2>/dev/null) || lcost=''
      [ -z "$lcost" ] || snap_u=$(jq -c --argjson c "$lcost" '.usage.cost = $c | .liveCostPartial = true' <<<"$snap_u" 2>/dev/null) || :
    fi
    tausage_put "$rid" "$aid" final "$cli" "$model" "$effort" "$sec" "$of" "$snap_u" "$act" "${REPO:-}" || :
  fi
  return "$cs_rc"
}

# Copy the self-heals list and declined findings into a read-only folder beside <worktree> (<worktree>.rv).
tarecords_prep() { # <worktree>
  local rv=$1.rv
  tarecords_drop "$1" || return 1
  mkdir -p "$rv" || { echo "conveyor: cannot create records folder $rv" >&2; return 1; }
  if [ -e "$SELFHEALS" ]; then
    cp "$SELFHEALS" "$rv/selfheals.jsonl" || { echo "conveyor: cannot copy self-heals from $SELFHEALS to $rv" >&2; tarecords_drop "$1"; return 1; }
  else
    : > "$rv/selfheals.jsonl" || { echo "conveyor: cannot create $rv/selfheals.jsonl" >&2; tarecords_drop "$1"; return 1; }
  fi
  stdb ask lines declined > "$rv/declined.jsonl" || { echo "conveyor: cannot read declined findings for $rv" >&2; tarecords_drop "$1"; return 1; }
  if [ -n "${psdir:-}" ]; then
    cp "$f.pages" "$rv/pages.jsonl" && cp "$f.topics" "$rv/topics.json" &&
      cp "$f.reviewed" "$rv/reviewed.jsonl" || { tarecords_drop "$1"; return 1; }
  fi
  chmod -R a-w "$rv" || { echo "conveyor: cannot make records folder $rv read-only" >&2; tarecords_drop "$1"; return 1; }
}

# Classify a tasess() invocation's structured JSONL events and stderr across claude, codex, opencode, and antigravity.
# Prints one cause (refused, filtered, quota_exceeded, rate_limited, login_failed, cut_off, cli_error, timed_out)
# or empty string on a clean exit-0 run with no adverse event. Reuses APISTATUS/SUBLIMIT/LOGINSAID/CODEXREFRESH.
ta_classify_events() { # <cli> <ev file> <err file> <rc> [<timed out: 1|0>]
  local cli=$1 ev=$2 err=$3 rc=$4 tout=${5:-0} cause='' tail_err=''
  if [ "$tout" = 1 ] || [ "$rc" = 124 ]; then
    echo timed_out
    return 0
  fi
  if [ -s "$ev" ]; then
    cause=$(jq -rRn --arg cli "$cli" --argjson rc "$rc" --arg login_rx "$LOGINSAID" --arg refresh_rx "$CODEXREFRESH" "$APISTATUS"'
      [inputs | select(test("\\S")) | fromjson? // empty | objects] as $evs
      | def is_login($t; $codex):
          ($t | test($login_rx; "i")) or ($codex and ($t | test($refresh_rx; "i")));
        def textof($x):
          if ($x | type) == "string" then $x
          elif ($x | type) == "object" then
            ([$x.code?, $x.type?, $x.reason?, $x.status?, $x.statusCode?, $x.message?, $x.error?]
              | map(if type == "string" then select(. != "") elif type == "number" then tostring else empty end)
              | join(" "))
          else "" end;
        def join_nl($arr):
          $arr | map(select(. != "")) | join("\n");
        def field($obj; $k):
          if ($obj | type) == "object" then $obj[$k] else null end;
        def objof($a; $b):
          if ($a | type) == "object" then $a else $b end;
        def apitext($t; $obj):
          (if ($obj | type) == "object" then [$obj.status?, $obj.code?, $obj.statusCode?] | map(numbers | tostring) | first else null end) as $num
          | if $num != null and ($num | test("^(429|5[0-9][0-9])$")) then "API Error: \($num) \($t)" else $t end;
        def err_cause($t; $obj; $codex):
          apitext($t; $obj) as $at
          | if is_login($t; $codex) then "login_failed"
            elif ($t | sublimit($codex) // null) != null or ($t | test("usage_limit_reached|usage_limit|quota|resource_exhausted"; "i")) then "quota_exceeded"
            elif ($at | apistatus($codex) // "") == "429" or ($t | test("rate[_ ]limit|\\b429\\b"; "i")) then "rate_limited"
            elif ($t | test("content[_ -]?filter|PROHIBITED_CONTENT|BLOCKLIST|\\bSPII\\b|\\bsafety\\b"; "i")) then "filtered"
            elif ($t | test("connection refused|econnrefused"; "i") | not) and ($t | test("usage_policy|content[_ -]?policy|refus"; "i")) then "refused"
            else "cli_error" end;
        def after_prev_end($arr; pred):
          ([range(0; $arr | length) as $i | select($arr[$i] | pred) | $i]) as $ends
          | if ($ends | length) >= 2 then $arr[($ends[-2] + 1):] else $arr end;
        def from_last_start($arr; pred):
          ([range(0; $arr | length) as $i | select($arr[$i] | pred) | $i] | last) as $st
          | if $st != null then $arr[$st:] else $arr end;
        def claude_c:
          after_prev_end($evs; .type == "result") as $try0
          | from_last_start($try0; .type == "system" and .subtype == "init") as $try
          | ([$try[] | select(.type == "result")] | last // null) as $res
          | ([$try[] | select(.type == "assistant")] | last // null) as $asst
          | if $res != null then
              ($res.stop_reason // field($res.message; "stop_reason") // field($res.result; "stop_reason") // "") as $sr
              | if $sr == "refusal" then "refused"
                elif $sr == "max_tokens" then "cut_off"
                elif $res.is_error == true then
                  err_cause(join_nl([textof($res.error), textof($res.result)]); objof($res.error; $res); false)
                elif $asst != null then
                  ($asst.stop_reason // field($asst.message; "stop_reason") // "") as $asr
                  | if $asr == "refusal" then "refused"
                    elif $asr == "max_tokens" then "cut_off"
                    else "" end
                else "" end
            elif $asst != null then
              ($asst.stop_reason // field($asst.message; "stop_reason") // "") as $asr
              | if $asr == "refusal" then "refused"
                elif $asr == "max_tokens" then "cut_off"
                else "" end
            else "" end;
        def codex_c:
          from_last_start($evs; .type == "thread.started") as $try
          | ([range(0; $try | length) as $i | select($try[$i].type == "turn.completed") | $i] | last // -1) as $lastDone
          | (first(
              range(0; $try | length) | ($try | length) - 1 - . | . as $i | $try[$i]
              | if (.type == "error" or .type == "turn.failed") then
                  if $rc == 0 and $i < $lastDone then empty
                  else
                    join_nl([textof(.error), textof(.message)]) as $t
                    | err_cause($t; objof(.error; .); true)
                  end
                else
                  ((if (.type == "item.completed" and field(.item; "type") == "agent_message") then "" else textof(.item) end)
                    + " " + textof(.reason) + " " + textof(.stop_reason) + " " + textof(.finish_reason) + " " + textof(.status)) as $t
                  | if ($t | test("content_filter"; "i")) then "filtered"
                    elif ($t | test("usage_policy"; "i")) then "refused"
                    elif ($t | test("max_output_tokens|max_tokens"; "i")) then "cut_off"
                    else empty end
                end
            ) // "");
        def opencode_c:
          ([range(0; $evs | length) as $i | select($evs[$i].type == "step_finish" or $evs[$i].type == "result") | $i] | last // -1) as $lastDone
          | (first(
              range(0; $evs | length) | ($evs | length) - 1 - . | . as $i | $evs[$i]
              | if .type == "error" then
                  if $rc == 0 and $i < $lastDone then empty
                  else
                    join_nl([textof(.error), textof(.message)]) as $t
                    | err_cause($t; objof(.error; .); false)
                  end
                else
                  (textof(.part) + " " + textof(.error) + " " + textof(.finish_reason) + " " + textof(.stop_reason) + " " + textof(.reason) + " " + textof(field(.part; "reason"))) as $t
                  | if ($rc == 0 and $i < $lastDone) then empty
                    elif ($t | test("content-filter|PROHIBITED_CONTENT|\\bsafety\\b"; "i")) then "filtered"
                    elif ($t | test("RESOURCE_EXHAUSTED|quota|usage_limit"; "i")) then "quota_exceeded"
                    elif ($t | test("rate[_ ]limit|\\b429\\b"; "i")) then "rate_limited"
                    elif ($t | test("max_tokens|length"; "i")) and (.type == "step_finish" or .type == "result" or .finish_reason != null or .stop_reason != null) then "cut_off"
                    else empty end
                end
            ) // "");
        def agy_c:
          after_prev_end($evs; .event == "result") as $try0
          | from_last_start($try0; .event == "init") as $try
          | ([range(0; $try | length) as $i | select($try[$i].event == "result") | $i] | last // -1) as $lastRes
          | (first(
              range(0; $try | length) | ($try | length) - 1 - . | . as $i | $try[$i]
              | if .event == "result" and field(.result; "status") == "ERROR" then
                  join_nl([textof(.result), textof(field(.result; "error")), textof(.error)]) as $t
                  | err_cause($t; objof(field(.result; "error"); objof(.result; .)); false)
                elif .type == "error" then
                  if $rc == 0 and $i < $lastRes then empty
                  else
                    join_nl([textof(.error), textof(.message)]) as $t
                    | err_cause($t; objof(.error; .); false)
                  end
                else
                  (textof(.result) + " " + textof(field(.result; "error")) + " " + textof(.error) + " "
                    + ((.finish_reason // .stop_reason // field(.result; "finishReason") // field(.result; "stopReason") // "") | tostring)) as $t
                  | if ($rc == 0 and $i < $lastRes) then empty
                    elif ($t | test("SAFETY|PROHIBITED_CONTENT|BLOCKLIST|SPII"; "i")) then "filtered"
                    elif ($t | test("RESOURCE_EXHAUSTED"; "i")) then "quota_exceeded"
                    elif ($t | test("rate[_ ]limit|\\b429\\b"; "i")) then "rate_limited"
                    elif ($t | test("MAX_TOKENS"; "i")) then "cut_off"
                    else empty end
                end
            ) // "");
        if $cli == "claude" then claude_c
        elif $cli == "codex" then codex_c
        elif $cli == "opencode" then opencode_c
        elif $cli == "antigravity" then agy_c
        else "" end
    ' "$ev" 2>/dev/null) || cause=''
    [ -z "$cause" ] || { echo "$cause"; return 0; }
  fi
  if [ "$rc" != 0 ]; then
    tail_err=$(tail -n 20 "$err" 2>/dev/null | tr -d '\000')
    printf '%s' "$tail_err" | jq -Rrn --arg cli "$cli" --arg login_rx "$LOGINSAID" --arg refresh_rx "$CODEXREFRESH" --arg t "$tail_err" "$APISTATUS"'
      ($cli == "codex") as $codex
      | if ($t | test($login_rx; "i")) or ($codex and ($t | test($refresh_rx; "i"))) then "login_failed"
        elif ($t | test("content[_ -]?filter|PROHIBITED_CONTENT|BLOCKLIST|\\bSPII\\b|\\bSAFETY\\b"; "i")) then "filtered"
        elif ($t | sublimit($codex) // null) != null or ($t | test("RESOURCE_EXHAUSTED|usage_limit_reached|quota"; "i")) then "quota_exceeded"
        elif ($t | apistatus($codex) // "") == "429" or ($t | test("rate[_ ]limit|\\b429\\b"; "i")) then "rate_limited"
        elif ($t | test("usage_policy"; "i")) then "refused"
        else "cli_error" end'
  fi
}

# Remove the read-only records folder (<worktree>.rv), without following a symlink.
tarecords_drop() { # <worktree>
  [ ! -L "$1.rv" ] && [ -d "$1.rv" ] && chmod -R u+w "$1.rv" 2>/dev/null
  rm -rf "$1.rv"
}

# Shared read-only shell and review-records instructions prepended by tasess() before each non-debug prompt.
tashellsay() { # <cli> <records dir> [review bin]
  local shell
  case $1 in
    claude)
      shell="Your shell (Bash) is read-only: run one command at a time, only what Claude Code itself accepts as read-only (such as git log, git show, git diff, git blame, git status, ls). It refuses writes, pipes (|), command chains (&&, ||, ;), redirects and environment variable prefixes"
      [ -z "${3:-}" ] || shell+=", and allows cb-ast, a read-only ast-grep (cb-ast run -p '<pattern>' -l <language> [<path>...])"
      shell+="." ;;
    codex)
      shell="Your shell runs in a read-only sandbox: you can read git history (git log, git show, git diff, git blame, git status, ls) and files, and writes are blocked." ;;
    opencode|antigravity)
      shell="$(agysay)." ;;
  esac
  printf '%s\nCopies of the review records are in %s (read-only): %s/selfheals.jsonl (the self-heals list) and %s/declined.jsonl (the declined findings). Either file is empty when none exist yet. Read them there; change nothing.' "$shell" "$2" "$2" "$2"
}

# Run one bounded test-action CLI session in <wt> with <prompt>, streaming events to <ev>, text to <txt> (and
# optionally also to <also>, for per-wave parsing), and stderr to <err>, under <lim> seconds with loginfallback()
# retry and TERM-stop cleanup. Each invocation is metered from its own temp event file before appending to <ev>.
# Reads caller's how, TAOF, tools, pm, sb, box (for debug) and stopped; sets rc.
tasess() { # <cli> <model> <effort> <acct> <wt> <prompt> <txt> <ev> <err> <lim> [<also>]
  local cli=$1 model=$2 effort=$3 acct=$4 wt=$5 prompt=$6 txt=$7 ev=$8 err=$9 lim=${10} also=${11:-}
  local _how=${how:-} _of=${TAOF:-${how:-testaction}} _tools=${tools:-Read,Grep,Glob,Bash} _pm=${pm:-default} _sb=${sb:-read-only} _box=() _restrict=() _allow=() _adddir=() _rv=$wt.rv _prompt=$prompt _rbin='' REVIEW_BIN='' txq=() tp='' tx txp k px='' tryev t0 cx=${CXACCT:-}
  local _rid=${TARUN_ID:-} _base_aid=${TAATTEMPT:-} _act=${TAACTION:-${how:-}} _try_n=0 _aid='' _track=0 _ramp=(0.2 0.5 1.0 2.0) _look=0 _timer='' _who='' _evsz='' _roll='' _rsz='' _cur_evsz='' _cur_rsz='' _live_u=''
  [[ $_rid =~ ^[0-9a-f]{12}$ ]] && [ -n "${TESTACTS:-}" ] && _track=1
  [ -n "$_base_aid" ] || _base_aid="${_of:-call}"
  [ "$cli" != codex ] || [ -z "$acct" ] || cx=$acct
  if [ "$_how" = debug ]; then
    _box=("${box[@]}")
  else
    case $cli in
      claude|codex|opencode|antigravity) ;;
      *) echo "unsupported CLI ${cli:-none} for test action" >> "$err"; rc=1; return 1 ;;
    esac
    _restrict=("${CLAUDE_RESTRICT[@]}")
    if [ "$cli" = claude ]; then
      reviewbin; _rbin=$REVIEW_BIN
      [ -z "$_rbin" ] || _allow=(--allowedTools 'Bash(cb-ast:*)')
      _adddir=(--add-dir "$_rv")
    elif [ "$cli" = antigravity ]; then
      _adddir=(--add-dir "$_rv")
    fi
    tarecords_prep "$wt" 2>> "$err" || { rc=1; return 1; }
    _prompt=$(tashellsay "$cli" "$_rv" "$_rbin")$'\n\n'"$prompt"
  fi
  if [ "$cli" = antigravity ]; then txq=(jq --unbuffered -Rrn "$AGYANSWER"); else txq=(jq --unbuffered -Rrj "$TATEXT"); fi
  rc=0
  # A try whose login failed, with the proxy as the builder's fallback, runs again at once through the proxy
  # (loginfallback()): its output is read once it is all written, so each try has its own writer and spend record.
  while :; do
    if [ -n "${ca_deadline:-}" ]; then
      ca_launch_ok || { rc=1; break; }
      lim=$((ca_deadline - EPOCHSECONDS))
      if [ "$lim" -le 0 ]; then rc=124; break; fi
      if [ -n "$stopped" ]; then rc=143; break; fi
      if [ -n "${ca_submitting:-}" ] && ! ca_submit; then
        state=failed
        why="Cannot publish the submitted pair count."
        rc=1
        break
      fi
    fi
    tryev=$(mktemp "${ev}.try.XXXXXX") || { echo "conveyor: cannot create temp event file for $ev" >&2; rc=1; break; }
    _try_n=$((_try_n + 1))
    _aid="${_base_aid}.t${_try_n}"
    _look=0 _evsz='' _roll='' _rsz=''
    t0=$SECONDS
    if [ "$_track" = 1 ]; then
      CXACCT=$cx tausage_put "$_rid" "$_aid" inflight "$cli" "$model" "$effort" 0 "$_of" '{}' "$_act" "${REPO:-}" "$tryev" 0 "" "" || :
    fi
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
          local settings
          settings=$(cardcompact "$HOST" claude "${_box[@]:1}") || exit 1
          _box=(--settings "$settings")
          cd "$wt" && proxyenv && cacheenv && acctrun "$d" && { [ "$_how" = debug ] || { REVIEW_BIN=$_rbin; reviewpath; }; } && exec timeout --kill-after=30 "$lim" claude -p --model "$model" --effort "$effort" --permission-mode "$_pm" \
            --tools "$_tools" "${_allow[@]}" "${_adddir[@]}" --setting-sources "" "${_box[@]}" --strict-mcp-config --no-session-persistence --output-format stream-json --verbose "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" "${_restrict[@]}" ;;
        codex) cd "$wt" && cxcardargs "" "$cx" </dev/null && codexsb "$_sb" sandbox </dev/null && exec timeout --kill-after=30 "$lim" codex exec --json "${CODEX_SB[@]}" "${CODEX_PX[@]}" -m "$model" -c "model_reasoning_effort=\"$effort\"" -c 'web_search="disabled"' - ;;
        opencode) REVIEW_TIMEOUT=$lim ocrun "$wt" "$model" "$effort" ro-shell ;;
        antigravity) REVIEW_TIMEOUT=$lim agyro "$wt" "$model" "$effort" "${_adddir[@]}" ;; # its read-only hooks file written before the worktree was made read-only (tastart())
        *) echo "unsupported CLI ${cli:-none} for test action" >&2; exit 1 ;;
      esac ) <<<"$_prompt" 1>&"$tx" 2>> "$err" & tp=$!
    if [ -n "$stopped" ]; then
      :
    elif [ "$_track" = 1 ]; then
      while :; do
        sleep "${_ramp[_look]:-2.0}" > /dev/null 8>&- & _timer=$!
        _look=$((_look + 1))
        _who=''
        kill -0 "$tp" 2>/dev/null && wait -n -p _who "$tp" "$_timer" 2>/dev/null; rc=$?
        kill "$_timer" 2>/dev/null; wait "$_timer" 2>/dev/null
        if [ -n "$stopped" ] || [ "${_who:-}" = "$tp" ]; then
          [ "${_who:-}" = "$tp" ] || { kill -0 "$tp" 2>/dev/null || { wait "$tp" 2>/dev/null; rc=$?; }; }
          break
        fi
        kill -0 "$tp" 2>/dev/null || { wait "$tp" 2>/dev/null; rc=$?; break; }
        [ -n "${_who:-}" ] || break
        _cur_evsz=$(p_stat "$tryev" 2>/dev/null) || _cur_evsz=''
        _cur_rsz=''
        if [ "$cli" = codex ]; then
          [ -n "$_roll" ] || _roll=$(CXACCT=$cx rollout "$tryev")
          [ -z "$_roll" ] || _cur_rsz=$(p_stat "$_roll" 2>/dev/null) || _cur_rsz=''
        fi
        if [ "$_cur_evsz" != "$_evsz" ] || [ "$_cur_rsz" != "$_rsz" ]; then
          _evsz=$_cur_evsz _rsz=$_cur_rsz
          _live_u=$(CXACCT=$cx tausage_read "$cli" "$tryev" "$model" "$effort" "$((SECONDS - t0))" "$_roll" live) || _live_u=''
          [ -z "$_live_u" ] || CXACCT=$cx tausage_put "$_rid" "$_aid" inflight "$cli" "$model" "$effort" "$((SECONDS - t0))" "$_of" "$_live_u" "$_act" "${REPO:-}" "$tryev" "$_cur_evsz" "$_roll" "$_cur_rsz" || :
        fi
      done
    else
      wait "$tp"; rc=$?
    fi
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
      CXACCT=$cx taspend "$cli" "$tryev" "$model" "$effort" "$((SECONDS - t0))" "$_of" "$_rid" "$_aid" "$_act" || :
    fi
    if [ "$_how" != optimize ] && [ -z "$stopped" ] && [ -z "$px" ] && loginfallback "$rc" "$cli" "$tryev" "$err"; then
      rm -f "$tryev"
      px=1
    else
      rm -f "$tryev"
      break
    fi
  done
  [ "$_how" = debug ] || tarecords_drop "$wt"
}
