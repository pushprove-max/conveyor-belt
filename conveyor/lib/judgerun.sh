# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# shellcheck disable=SC2154 # d, model, effort and js are judgecall1()'s locals, read in its subshell
# A judge call's run under the step watch (judgecall(), judgecall1(), judgefinish() and judgetry()): its input (the staged change,
# Codex's model id) and its CLI in one background subshell that watch() (lib/session.sh) watches, so a git command or
# CLI that hangs is ended after STUCK seconds, as a review's CLI is; and the review's section on the card's tests
# before it (pretestseen()). Sourced by lib/review.sh.

# The action a judge's live record names while its input is written, before its CLI starts (judgerun()).
JUDGEGIT="the judge's input is written (git)"
# <action> as the action of <worktree>.live from watch()'s next look on (its <live file>.act). Never fails: the live
# record is what the Board shows, and a write of it that failed does not stop the step.
judgeact() { { printf '%s\n' "$2" > "$1.live.act.tmp" && mv -f "$1.live.act.tmp" "$1.live.act"; } 2>/dev/null || :; } # <worktree> <action>
# Runs <function> (judgeclaude(), judgeoc() or judgecodex(): a judge's input, then its CLI) in the background under
# watch(), as a review runs its CLI: its live record's action is JUDGEGIT until the function names CALLACT as its CLI
# starts. Returns the function's exit. One that watch() ends (no progress for STUCK seconds) ends with every process
# under it (endall(), lib/session.sh): a git command that hangs is a child of the step, and a kill of the step alone
# would leave it running.
judgerun() { # <worktree> <model> <effort> <function> <worktree> <instructions> <the brief and the findings>
  local jw=$1 jm=$2 je=$3; shift 3
  judgeact "$jw" "$JUDGEGIT"
  ( j=''; trap '[ -z "$j" ] || endall "$j"; exit 143' TERM; "$@" & j=$!; wait "$j" ) 8>&- &
  watch $! "$jw.judge.events" "$jw.live" "${CALLSTEP:-review}" "$jm" "" "$je" "${agent:-}" # agent: judgecall1()'s, the judge seat's CLI
}
# An input a judge's subshell could not write (<worktree>.rv/failed, why): prints judgecall()'s failed line and removes
# <worktree>.rv. Fails when there is none.
judgeout() { # <worktree>
  [ -s "$1.rv/failed" ] || return 1
  jq -cn --rawfile r "$1.rv/failed" '{failed: ($r | rtrimstr("\n"))}'; rm -rf "$1.rv"
}
judgediff() { git -C "$1" diff --cached > "$1.rv/staged.diff" || { echo "the staged change could not be written for the judge" > "$1.rv/failed"; return 1; }; } # <worktree>: the staged change, the file a Claude or OpenCode judge is given
# Whether a staged change of <lines> lines is whole in the judge's message (judgefindings(), lib/review.sh): some, and
# under JUDGEDIFFLINES lines. JUDGEDIFFHEAD: the line judgefindings() puts before it.
JUDGEDIFFLINES=1200 JUDGEDIFFHEAD='# The staged change (git diff --cached)'
judgediffinline() { [ "$1" -gt 0 ] && [ "$1" -lt "$JUDGEDIFFLINES" ]; } # <lines>
# Prints 1 when <the findings part> (judgefindings()'s own output, never the brief or other text before it in the
# message) starts with the whole staged change, else nothing: the JUDGEINLINE that judged() and replay() give
# judgecall() with that part.
judgeinlined() { [[ $1 != "$JUDGEDIFFHEAD"$'\n'* ]] || echo 1; } # <the findings part>
# What a Claude or OpenCode judge is told of the file of the staged change (judgediff()), after <lead>: nothing when
# its caller says the message holds the whole change (JUDGEINLINE, judgeinlined()), as a judge told of the file reads
# the change a second time; every other call (one with no findings part, as hollowproof()'s) is told of it.
judgediffsay() { # <worktree> <lead>
  [ -n "${JUDGEINLINE:-}" ] || printf '\n\n%s' "$2: the staged change (\`git diff --cached\`) is the file $1.rv/staged.diff. Read it there, in parts if it is large."
}
# The input and CLI of a Claude, OpenCode or Codex judge, each run by judgerun() in its subshell, with judgecall1()'s
# locals (model, effort, js; d, the Claude account acctenv() gave). A Codex one writes the model id codexmodel() resolves
# to <worktree>.rv/model, its answer form (codexcaps() schema) to <worktree>.rv/judge.schema.json and, with no Codex
# sandbox (codexsb()), the tree of the staged change to <worktree>.rv/tree, which judgetry() reads after it.
judgeclaude() { # <worktree> <instructions> <the brief and the findings>
  local p sc
  judgediff "$1" || return 1
  # A review's tools (reviewtools(), whose claudedyn() sets CLAUDE_DYN and CONVEYOR_CLAUDESCHEMA, lib/control.sh: a claude
  # --help it reads, under the watch too), the cb-ast shell for the review's judge and its replay alone.
  case ${CALLSTEP:-review} in review | replay) reviewtools ;; *) reviewtools noshell ;; esac
  [ "$CONVEYOR_CLAUDESCHEMA" != 1 ] || [[ ${CALLSTEP:-review} != @(review|replay) ]] || { sc=$(<"$CODE/schema/judge.schema.json") && js=(--json-schema "${sc//$'\n'/}"); } \
    || { echo "the answer form of the judge (schema/judge.schema.json) could not be read" > "$1.rv/failed"; return 1; }
  serenaargs "$1" "$([ "${CALLSTEP:-review}" != review ] || echo judge)" claude # Serena for a card's judge, by the rule Serena (lib/serena.sh)
  p=$2$SERENA_SAY$(judgediffsay "$1" "$REVIEW_SAY")
  cd "$1" && proxyenv && cacheenv && acctrun "$d" && reviewpath && slot_keepwords && judgeact "$1" "${CALLACT:-the judge reads the findings}" \
    && exec "${KEEP[@]}" timeout --kill-after=30 "$REVIEW_TIMEOUT" claude -p --model "$model" --effort "$effort" "${REVIEW_TOOLS[@]}" "${SERENA_A[@]}" \
      --add-dir "$1.rv" --no-session-persistence --output-format stream-json --verbose "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" "${js[@]}" \
      <<<"$(rulesfirst "$1" "$p" "$3")" > "$1.judge.events" 2> "$1.judge.err"
}
judgeoc() { # <worktree> <instructions> <the brief and the findings>
  judgediff "$1" || return 1
  judgeact "$1" "${CALLACT:-the judge reads the findings}"
  ocrun "$1" "$model" "$effort" <<<"$(rulesfirst "$1" "$2$(judgediffsay "$1" "You have no shell")" "$3")" > "$1.judge.events" 2> "$1.judge.err"
}
judgecodex() { # <worktree> <instructions> <the brief and the findings>
  local m t
  m=$(codexmodel "$model") || { printf '%s\n' "$m" > "$1.rv/failed"; return 1; }
  printf '%s\n' "$m" > "$1.rv/model" || return 1
  # codexcaps() may read codex's help and features list on a cache miss, under the watch too.
  codexcaps; [[ " $CODEX_CAPS " != *" schema "* ]] || [[ ${CALLSTEP:-review} != @(review|replay) ]] || { jq -c "$CXSTRICT" "$CODE/schema/judge.schema.json" > "$1.rv/judge.schema.json" && js=(--output-schema "$1.rv/judge.schema.json"); } \
    || { rm -f "$1.rv/judge.schema.json"; echo "the answer form of the judge (schema/judge.schema.json) could not be written for Codex" > "$1.rv/failed"; return 1; }
  [ "${CODEX_SB[0]}" = -s ] || { t=$(git -C "$1" write-tree) && printf '%s\n' "$t" > "$1.rv/tree"; } || { echo "the staged change could not be read before the judge" > "$1.rv/failed"; return 1; }
  # The answer file (-o) by its real path, as a review's is (codexreview(), lib/review.sh): Codex refuses a symlink in it.
  cd "$1" && cxcardargs && serenaargs "$1" "$([ "${CALLSTEP:-review}" != review ] || echo judge)" codex && reviewbin && reviewpath && slot_keepwords && judgeact "$1" "${CALLACT:-the judge reads the findings}" \
    && exec "${KEEP[@]}" timeout --kill-after=30 "$REVIEW_TIMEOUT" codex exec --json "${CODEX_SB[@]}" "${CODEX_PX[@]}" "${SERENA_A[@]}" -m "$m" \
      -c "model_reasoning_effort=\"$effort\"" -c 'web_search="disabled"' -c "model_auto_compact_token_limit=$CODEXCOMPACT" "${js[@]}" -o "$(p_realpath "$1.judge")" - \
      <<<"$(rulesfirst "$1" "$2$SERENA_SAY" "$3")" > "$1.judge.events" 2> "$1.judge.err"
}
# The section the review right after the card's test run before its first review (pretest(), lib/cardland.sh: pretold)
# reads after the trailers and D<n> lines, never part of what a reused review compares (cardreview()'s cseen, lib/card.sh):
# the run's counts (testcounts(), lib/records.sh, of <worktree>.test) and the changed lines no test reached
# (<worktree>.uncovered, testlist.sh uncovered()), by file, or why they are unknown. No time and no path but the
# worktree's files. A coverage file of any other shape, or none, adds no coverage line.
pretestseen() { # <worktree>
  local k u
  k=$(testcounts "$1.test") && [ -n "$k" ] || k='{}'
  u=$(jq -cs 'if length == 1 then .[0] else null end' "$1.uncovered" 2>/dev/null) || u=null
  jq -rn --argjson k "$k" --argjson u "${u:-null}" '
    "\n\n# The card'"'"'s tests before this review\nThe engine ran the test files that the card'"'"'s change adds or changes before this review. "
    + (if $k.total == null then "The runner printed no counts." # testcounts() gives the four counts all, or none
       else "Counts: \($k.total) tests, \($k.passed) passed, \($k.failed) failed, \($k.skipped) skipped"
         + (if $k.files == null then "." else ", from \($k.files) test file\(if $k.files == 1 then "" else "s" end)." end) end)
    + (if ($u | type) != "object" then ""
       elif ($u.uncovered | type) == "array" and ($u.uncovered | length) > 0
         and all($u.uncovered[]; type == "object" and (.file | type) == "string" and (.lines | type) == "string")
       then "\nThe changed lines that no test reached (the coverage report):" + ($u.uncovered | map("\n- \(.file): \(.lines)") | add)
       elif ($u.unknown | type) == "string" then "\nThe changed lines that no test reached are unknown: \($u.unknown)"
       else "" end)'
}
# A refused tool matters only if the call fails or its answer cannot be read.
JUDGEREFUSED='if .refused and .failed then .failed += ", the guard refused the tool \(.refused)" else . end | del(.refused)'
# Fold a stalled first judge try ($1: {reason, spent}) into result ($2) via BOTHTRIES.
# Keeps the stall unread note only when try 1 has no readable usage, without double-counting sec.
judgefold() { # <first json> <result json> <fallback model> <total sec>
  local r
  r=$(jq -c --arg m "$3" 'if $m != "" then .model //= $m else . end' <<<"$2") || return 1
  jq -c --argjson f "$1" --argjson s "$4" "$BOTHTRIES"'
    | .sec //= $s
    | if ($f.spent.usage | type) != "object" and (($f.spent.unread | strings) // "") != "" then
        .unread = ([$f.spent.unread, ((.unread | strings) | select(. != $f.spent.unread))] | join(" "))
      else . end' <<<"$r"
}
# One judge call, read-only as a review is (claudereview(), codexreview(), opencodereview(), antigravityreview()): its answer in
# <worktree>.judge. Prints its fields as one JSON object, {model, effort, sec} and, when they can be read, tokens,
# usage and stats (turns, tool calls by name, models, as the review's line has them), and unread (why) when the usage
# read is missing or only part of what it used (an OpenCode judge's holding its cost, usage.cost, when it reports one); one that fails prints them with failed (why) and fails.
# The check of a Fix hollow cases card (hollowproof(), lib/speedproof.sh) runs it on another seat: CALLSEAT, a seat as seat() prints it, with CALLSTEP and CALLACT the step and action its live record shows.
# A Claude, OpenCode or Codex judge runs under watch() from its input on (judgerun()): one that makes no progress for STUCK seconds (a git command or its CLI that hangs) is ended and runs once more after REVIEW_PAUSE; a second such
# end fails it with stalled (the time <worktree>.stalled held), and card() blocks the card on it. An agy one (agyjudge()) does not run under watch().
# The review's judge and its replay on a claude that takes --json-schema (claudedyn(), lib/control.sh) get schema/judge.schema.json, read by jq/judgelines.jq; on a codex that takes --output-schema (codexcaps() schema), that schema made strict (CXSTRICT) as a file in <worktree>.rv for the call alone, its JSON answer read by jq/judgelines.jq too and an answer that is not such JSON kept as it is; on agy, the schema by --json-schema (agyjudge(), lib/agy.sh).
# While it runs, <worktree>.live.judge marks the live record as the judge's: a stop then (stopped(), lib/session.sh) puts the review's own model and CLI on its line.
judgecall() { local jrc; : > "$1.live.judge" 2>/dev/null; judgecall1 "$@"; jrc=$?; rm -f "$1.live.judge"; return $jrc; } # <worktree> <instructions> <the brief and the findings>
judgecall1() { # <worktree> <instructions> <the brief and the findings>: judgecall()'s call
  # shellcheck disable=SC2034 # PROXY_ROLE is read by proxyroute() in lib/control.sh
  local s=${CALLSEAT:-} model effort agent d p rc sec s0 s0_all f='' roll run='' t='' js=() retry mid='' first='' PROXY_ROLE=reviewer # the review's route (proxyroute())
  [ -n "$s" ] || s=$(judgeseat) || { jq -cn '{failed: "the control record names no judge, and no installed CLI offers a model of another family than the reviewer runs on"}'; return 1; }
  jqget "$s" model model effort effort agent agent || model='' effort='' agent=''
  d=$(seatwait judge "$s" "$1" "${CALLSTEP:-review}") || { jq -cn --arg m "$model" --arg r "$d" '{model: $m, failed: $r}'; return 1; } # the CLI the seat names, never another; one gone for a moment is waited for
  rm -f "$1.stalled"; sec=0 s0=$SECONDS s0_all=$SECONDS
  # A try that made no progress for STUCK seconds (watch()) runs once more after REVIEW_PAUSE, as a review's does (reviewed()).
  judgetry "$@" || return 1
  if [ ! -e "$1.stalled" ]; then
    judgefinish "$@"
    return
  fi
  # Save try 1's parsed spent JSON before judgetry() overwrites $1.judge.events for try 2.
  first=$(jq -cn --arg m "${mid:-$model}" --arg e "$effort" --argjson s "$sec" --arg a "$agent" --argjson sp "${f:-null}" \
    '(($sp // {}) | .model //= $m | .effort //= $e | .sec //= $s | (if $a == "" then . else .cli //= $a end)
      | if (.usage | type) == "object" then .
        else .unread = (["The usage of the first judge try is missing because it stalled.", (.unread | strings)] | join(" ")) end) as $p
     | {reason: "stalled", spent: $p}') || return 1
  echo "conveyor: card ${1##*/}: its judge made no progress for ${STUCK}s: ended, and run once more after ${REVIEW_PAUSE}s" >&2
  sleep "$REVIEW_PAUSE"
  # Reset s0 so try 2 records only its own duration and BOTHTRIES does not double-count try 1.
  s0=$SECONDS sec=0 f='' mid=''
  retry=$(judgetry "$@" && judgefinish "$@"); rc=$?
  if [ -n "$retry" ] && ! jq -e 'has("firstTry")' <<<"$retry" >/dev/null 2>&1; then
    retry=$(judgefold "$first" "$retry" "$model" "$((SECONDS - s0_all))") || return 1
    [ "${CALLSTEP:-}" != sort ] || healsspend "$retry" sort || return 1
  fi
  printf '%s\n' "$retry"
  return "$rc"
}
judgefinish() { # judgecall1's result after the last try
  local p3
  [ -z "$mid" ] || model=$mid
  f=$(jq -c --arg m "$model" --arg e "$effort" --argjson s "$sec" --arg a "$agent" '(. // {model: $m, effort: $e, sec: $s}) | if (.usage | type) == "object" or (.unread | type) == "string" then . else . + {unread: "the judge output holds no token usage"} end | if $a == "" then . else . + {cli: $a} end' <<<"${f:-null}" 2>/dev/null || printf '%s\n' "$f") # f, else {model, effort, sec}, with unread when no usage was read, as a review's: spent() (lib/records.sh) and jq/rows.jq count a fit line with neither as no call (fitrec(), lib/claim.sh); cli: the CLI its seat ran it on (the Card Inspector's model pill)
  if [ -n "$first" ]; then
    f=$(judgefold "$first" "$f" "$model" "$((SECONDS - s0_all))") || return 1
  fi
  if [ "${CALLSTEP:-}" = sort ]; then
    # Self-heals saves this try (with any stalled try 1 folded in) before returning.
    healsspend "$f" sort || return 1
  fi
  # A second stall fails it, with when its progress stopped (stalled), which card() blocks the card on.
  [ ! -e "$1.stalled" ] || { d=$(<"$1.stalled"); rm -f "$1.stalled"; jq -c --arg t "$d" --arg s "${CALLSTEP:-review}" '. + {failed: "the judge stalled twice at \($s): no progress since \($t)", stalled: $t}' <<<"$f"; return 1; }
  [ $rc = 0 ] && [ -s "$1.judge" ] && { printf '%s\n' "$f"; return 0; }
  # Its login failed and the proxy is the reviewer's fallback: asked again at once through the proxy. Its sec counts
  # the failed call too, so the step's time outside the calls (bookSec) does not hold it.
  ! loginfallback "$rc" "$agent" "$1.judge.events" "$1.judge.err" \
    || { p3=$(PROXY_NOW=1 judgecall "$@"); rc=$?; if [ -z "$first" ]; then plussec "$sec" "$p3"; else judgefold "$(jq -cn --argjson sp "$f" '{reason: "stalled", spent: $sp}')" "$p3" "$model" "$((SECONDS - s0_all))"; fi; return $rc; }
  if [ "$agent" = codex ] && [ -n "$NOSTART_LOGIN" ] && [ "$(proxyroute codex)" != proxy ]; then
    jq -c '. + {signin: true, failed: "the Codex judge sign-in is missing or was refused. Run codex login"}' <<<"$f"
    return 1
  fi
  jq -c --arg r "the judge call failed ($(exitsaid "$rc" "$REVIEW_TIMEOUT")), or gave no answer" '. + {failed: $r} | '"$JUDGEREFUSED" <<<"$f"; return 1
}
# One try of judgecall(), in its shell: it sets judgecall1()'s rc, sec (from s0, so a retry without stall holds the
# first's too; a retry after a stall resets s0), f, mid and t; one that cannot start prints judgecall()'s failed line and fails.
judgetry() { # <worktree> <instructions> <the brief and the findings>
  local jl answer; rm -f "$1.judge" "$1.judge.events"
  jqran jl judgelines.jq || { jq -cn '{failed: "the judge'\''s reading of its answer (jq/judgelines.jq) could not be read at this loop'\''s commit"}'; return 1; } # the file of the loop's commit, which fits its HEALSONE (lib/paths.sh)
  # Its live record names the step it is in: JUDGEGIT until its CLI starts (judgerun()); an agy judge's, CALLACT from the start.
  jq -cn --arg m "$model" --arg e "$effort" --arg s "${CALLSTEP:-review}" --arg a "$(if [ "$agent" = antigravity ]; then echo "${CALLACT:-the judge reads the findings}"; else echo "$JUDGEGIT"; fi)" '{step: $s, at: (now | todate), last: null, turns: 0, model: $m, action: $a} + (if $e == "" then {} else {effort: $e} end)' > "$1.live.tmp" && mv -f "$1.live.tmp" "$1.live"
  if [ "$agent" = claude ]; then
    # The card's review account, else its builder's; the staged change is a file given to it alone; a review's tools (reviewtools()), the cb-ast shell for the review's judge and its replay alone.
    d=$(acctenv "${RACCT:-$ACCT}") || { jq -cn --arg r "$d" '{failed: $r}'; return 1; }
    rm -rf "$1.rv"; mkdir "$1.rv" || { jq -cn '{failed: "the staged change could not be written for the judge"}'; return 1; }
    judgerun "$1" "$model" "$effort" judgeclaude "$@"; rc=$?; sec=$((SECONDS - s0)); ! judgeout "$1" || return 1; rm -rf "$1.rv"
    f=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$SESSIONREAD" "$1.judge.events" 2>/dev/null | tail -n 1 | jq -c '{model, effort, sec, tokens, usage, cacheFirst, stats, unread, ok} | del(.[] | nulls)' 2>/dev/null)
    [ $rc != 0 ] || { [ "$(jq -r .ok <<<"$f" 2>/dev/null)" = true ] \
      && jq -Rrn '[inputs | fromjson? // empty | objects | select(.type == "result")] | last | '"$HEALSONE$jl" "$1.judge.events" > "$1.judge" 2>/dev/null; } || rc=1
    # Should a write get through all the same, the worktree is put back to the change the review read.
    git -C "$1" restore -q --worktree -- . && git -C "$1" clean -fdq || rc=1
    f=$(jq -c 'del(.ok)' <<<"$f" 2>/dev/null)
  elif [ "$agent" = opencode ]; then
    # Run as an OpenCode review is (ocrun()), with the staged change a file given to it alone.
    command -v opencode >/dev/null || { jq -cn --arg m "$model" '{model: $m, failed: "the judge is the OpenCode model \($m), and OpenCode (opencode) is not on PATH"}'; return 1; }
    rm -rf "$1.rv"; mkdir "$1.rv" || { jq -cn '{failed: "the staged change could not be written for the judge"}'; return 1; }
    judgerun "$1" "$model" "$effort" judgeoc "$@"; rc=$?; sec=$((SECONDS - s0)); ! judgeout "$1" || return 1; rm -rf "$1.rv"
    # Its session, for tidy() to delete, as the review's (opencodereview()); not for the replay and sort judges, whose
    # worktrees are removed with no tidy() (lib/replay.sh, lib/heals.sh, lib/healsrejudge.sh), so nothing reads the file.
    case ${CALLSTEP:-} in replay | sort) ;; *) ocidkeep "$1" "$1.judge.events" ;; esac
    # A judge can decide before its last step. Other callers need just the final answer.
    answer=$OPENCODEANSWER
    [[ ${CALLSTEP:-review} != @(review|replay) ]] || answer='[inputs | fromjson? | objects | select(.type == "text") | .part.text? | strings] | join("\n") | select(. != "")'
    [ $rc != 0 ] || jq -Rrn "$answer" "$1.judge.events" > "$1.judge" 2>/dev/null || rc=1
    git -C "$1" restore -q --worktree -- . && git -C "$1" clean -fdq || rc=1
    f=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$OCREVIEWREAD" "$1.judge.events" 2>/dev/null | tail -n 1 | jq -c '{model, effort, sec, tokens, usage, stats, unread} | .stats.models = [.model] | del(.[] | nulls)' 2>/dev/null) # OCREVIEWREAD gives model and stats in each object
  elif [ "$agent" = antigravity ]; then agyjudge "$1" "$2" "$3" "$model" "$effort" || return 1 # lib/agy.sh: it sets rc, sec and f
  else
    codexsb read-only; js=()
    rm -rf "$1.rv"; mkdir "$1.rv" || { jq -cn '{failed: "the staged change could not be read before the judge"}'; return 1; }
    judgerun "$1" "$model" "$effort" judgecodex "$@"; rc=$?; sec=$((SECONDS - s0)); ! judgeout "$1" || return 1
    # The model id, the tree and the answer form (judgecodex()) that the subshell wrote; none, from a try ended before it wrote them.
    mid=$(cat "$1.rv/model" 2>/dev/null) t=$(cat "$1.rv/tree" 2>/dev/null); [ ! -e "$1.rv/judge.schema.json" ] || js=(--output-schema "$1.rv/judge.schema.json")
    # With no Codex sandbox (codexsb()), the worktree is put back after the judge, as after an OpenCode one.
    [ "${CODEX_SB[0]}" = -s ] || [ -z "$t" ] || cxputback "$1" "$t" || rc=1
    rm -rf "$1.rv"; [ ${#js[@]} = 0 ] || [ $rc != 0 ] || { p=$(jq -Rrs "$HEALSONE"'{structured_output: (fromjson? // null)} | '"$jl" "$1.judge" 2>/dev/null) && [ -n "$p" ] && printf '%s\n' "$p" > "$1.judge"; }
    roll=$(rollout "$1.judge.events"); [ -z "$roll" ] || run=$(cxtotal "$roll")
    f=$(jq -cRn --arg m "${mid:-$model}" --arg e "$effort" --argjson s "$sec" --argjson run "${run:-null}" --argjson approvals "$(cxchecks "$roll")" --rawfile roll "${roll:-/dev/null}" "$REVIEWREAD" "$1.judge.events" 2>/dev/null | tail -n 1 | jq -c '.stats.models = [.model]' 2>/dev/null)
    [ -z "$roll" ] || rm -f "$roll"
  fi
  return 0 # a read above that failed (no events: a try ended before its CLI) leaves f empty, and is no failure to start
}
