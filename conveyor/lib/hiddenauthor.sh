# SPDX-License-Identifier: Apache-2.0
# Opt-in pilot: one independent pre-build hidden-test author agent on bug cards with Done-when criteria
# (rules.hiddenauthor in control.json, off when unset). Runs in a clean detached worktree of baseline main before
# the builder starts, reads only the issue body, Done-when items and main, and submits candidates exclusively via
# `conveyor.sh hidden put` (commands/hidden.sh). Records pilot yield at $ST/kept/<card>/<card>.hiddenauthor.json and
# appends a `hiddenauthor` step line so spend counts toward card, issue and day limits.
# Failures, invalid answers, and rejected candidates never block the card from building. Sourced by lib/card.sh.
HIDDEN_AUTHOR_TIMEOUT=300

# Whether rules.hiddenauthor is enabled in the control record (CARDCTL when set, else ctl).
hiddenauthoron() {
  local cc=${CARDCTL:-}
  [ -n "$cc" ] || cc=$(ctl 2>/dev/null) || return 1
  jq -e '.rules.hiddenauthor == true' <<<"$cc" >/dev/null 2>&1
}

# Whether cardbuild() should run the pre-build hidden-test author on this card: pilot flag on, fresh build (no branch,
# no resume mode), positive issue number, no hidden.json stored yet, bug card (labels.type), not a special proof card,
# and at least one Done-when item (SPLITSIZE, lib/slices.sh).
hiddenauthorneed() { # <card> <issue number> <issue json> <branch> <mode> <speedfile>
  local n=$2 issue=$3 br=$4 mode=$5 sf=$6 pk
  hiddenauthoron || return 1
  [ -z "$br" ] && [ -z "$mode" ] && [ -z "$sf" ] && [[ $n =~ ^[1-9][0-9]*$ ]] && [ -n "$issue" ] || return 1
  [ ! -e "$HIDDEN/$n/hidden.json" ] || return 1
  jq -e --arg t "$TYPE" 'any(.labels[]?; .name == $t)' <<<"$issue" >/dev/null 2>&1 || return 1
  for pk in "$FIXFAILS" "$WAITFIX" "$HOLLOWFIX" "$DELFILE" "$MAKERUN"; do
    ! speedfile "$issue" "$pk" >/dev/null 2>&1 || return 1
  done
  ! alonefile "$issue" >/dev/null 2>&1 || return 1
  jq -e --arg area "${AREA:-}" "$SPLITSIZE"' | (.doneWhen | length) > 0' <<<"$issue" >/dev/null 2>&1
}

# Builds the prompt handed to the independent hidden-test author: only baseline main SHA, pack test patterns, the issue
# title and body, and its Done-when criteria (no builder prompt, rules or worktree).
hiddenauthorprompt() { # <issue json> <base sha>
  local pats dw
  packget tests.patterns pats 2>/dev/null || pats='[]'
  dw=$(jq -r --arg area "${AREA:-}" "$SPLITSIZE"' | .doneWhen | to_entries | map("D\(.key + 1): \(.value)") | join("\n")' <<<"$1") || return 1
  jq -rn --argjson i "$1" --arg sha "$2" --arg pats "$pats" --arg dw "$dw" \
    --argjson maxf "$HIDDENFILES" --argjson maxs "$HIDDENSAYS" \
    '"You are an independent pre-build test author writing hidden acceptance tests against baseline \($sha[0:12]).\n"
    + "You have only the issue below, its Done-when criteria, and this read-only checkout of main.\n"
    + "Draft at most \($maxf) NEW test files that:\n"
    + "- match the repository test patterns: \($pats)\n"
    + "- do not already exist on main\n"
    + "- fail on baseline main for the bug described below (not from a syntax error or unknown runner file type)\n"
    + "- pass once the bug is fixed\n"
    + "- each carry a single-line behavioral description in `says` (<= \($maxs) characters, no newlines)\n\n"
    + "Return exactly one JSON object and nothing else:\n"
    + "{\"candidates\":[{\"path\":\"<relative test path>\",\"says\":\"<one sentence>\",\"content\":\"<full file text>\"}]}\n"
    + "If you cannot write a reliable failing test from baseline main, return {\"candidates\":[]}.\n\n"
    + "# Issue #\($i.number): \($i.title // "")\n\n\($i.body // "")\n\n"
    + "# Done when\n\($dw)"'
}

# Formats a sanitized failure reason for a non-zero hiddenauthorcall() exit from <awt>.events and <awt>.err.
hiddenauthorerr() { # <awt> <rc>
  local raw
  raw=$( { [ ! -s "$1.events" ] || jq -rRn "$NOSTARTSAID" "$1.events" 2>/dev/null; [ ! -s "$1.err" ] || tail -n 20 "$1.err" 2>/dev/null; } | tr -d '\000' )
  raw=$(cliwords "$raw" | jq -Rrs 'split("\n") | map(select(. != "")) | join("; ")')
  printf '%s%s\n' "$(exitsaid "$2" "$HIDDEN_AUTHOR_TIMEOUT")" "${raw:+: $raw}"
}

# Runs one read-only author call in the detached baseline main worktree <awt>. Writes the raw text answer to
# <awt>.answer and usage metadata ({model, effort, cli, sec, tokens, usage} or {..., unread}) to <awt>.meta.
# Uses CONVEYOR_HIDDEN_AUTHOR_CMD when set (matching CONVEYOR_SPLIT_CMD in lib/slices.sh).
# On non-zero exit, prints a sanitized reason from <awt>.events/<awt>.err (hiddenauthorerr()).
# Cleans up ephemeral OpenCode/Antigravity sessions before returning (ocpurge()/agypurge(), lib/claudelast.sh).
hiddenauthorcall() { # <awt> <prompt> <control record>
  local awt=$1 p=$2 cc=$3 s model='' effort=medium agent='' rc=1 sec=0 d roll='' o meta='{}'
  if [ -n "${CONVEYOR_HIDDEN_AUTHOR_CMD:-}" ]; then
    sec=$SECONDS
    (cd "$awt" && exec timeout --kill-after=10 "$HIDDEN_AUTHOR_TIMEOUT" bash -c "$CONVEYOR_HIDDEN_AUTHOR_CMD" <<<"$p" > "$awt.answer" 2>"$awt.err" 8>&- 9>&-); rc=$?
    sec=$((SECONDS - sec))
    if [ -s "$awt.meta" ] && jq -e 'objects' "$awt.meta" >/dev/null 2>&1; then
      meta=$(jq -c --argjson s "$sec" '.sec //= $s' "$awt.meta")
    else
      meta=$(jq -cn --argjson s "$sec" '{sec: $s, unread: "no usage metadata"}')
    fi
    printf '%s\n' "$meta" > "$awt.meta"
    [ "$rc" = 0 ] || hiddenauthorerr "$awt" "$rc"
    return "$rc"
  fi
  s=$(seat builder "$cc" 2>/dev/null) && jqget "$s" model model effort effort agent agent || { echo "no builder model"; return 1; }
  [ "$effort" != null ] || effort=medium
  sec=$SECONDS
  case $agent in
    claude)
      d=$(acctenv "${ACCT:-}") || { echo "$d"; return 1; }
      reviewtools
      (cd "$awt" && proxyenv && cacheenv && acctrun "$d" && reviewpath && exec timeout --kill-after=30 "$HIDDEN_AUTHOR_TIMEOUT" \
        claude -p --model "$model" --effort "$effort" "${REVIEW_TOOLS[@]}" --no-session-persistence \
        --output-format stream-json --verbose "${CLAUDE_DYN[@]}" "${CLAUDE_HL[@]}" <<<"$p" > "$awt.events" 2>"$awt.err" 8>&- 9>&-); rc=$?
      sec=$((SECONDS - sec))
      meta=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$SESSIONREAD" "$awt.events" 2>/dev/null | tail -n 1)
      jq -e 'objects' <<<"$meta" >/dev/null 2>&1 || meta=$(jq -cn --arg m "$model" --arg e "$effort" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the author output could not be read"}')
      [ "$rc" != 0 ] || jq -Rrn '[inputs | fromjson? // empty | objects | select(.type == "result")] | last | .result | strings' "$awt.events" > "$awt.answer" 2>/dev/null || rc=1 ;;
    codex)
      model=$(codexmodel "$model") || { echo "$model"; return 1; }
      : > "$awt.answer" && o=$(p_realpath "$awt.answer"); codexsb read-only
      (cd "$awt" && codexargs && reviewbin && reviewpath && exec timeout --kill-after=30 "$HIDDEN_AUTHOR_TIMEOUT" \
        codex exec --json "${CODEX_SB[@]}" "${CODEX_PX[@]}" -m "$model" -c "model_reasoning_effort=\"$effort\"" \
        -c 'web_search="disabled"' -o "$o" - <<<"$p" > "$awt.events" 2>"$awt.err" 8>&- 9>&-); rc=$?
      sec=$((SECONDS - sec))
      roll=$(rollout "$awt.events"); [ -z "$roll" ] || rm -f "$roll"
      meta=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" --argjson run null --rawfile roll /dev/null "$REVIEWREAD" "$awt.events" 2>/dev/null | tail -n 1)
      jq -e 'objects' <<<"$meta" >/dev/null 2>&1 || meta=$(jq -cn --arg m "$model" --arg e "$effort" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the author output could not be read"}') ;;
    opencode)
      (REVIEW_TIMEOUT=$HIDDEN_AUTHOR_TIMEOUT ocrun "$awt" "$model" "$effort" <<<"$p" > "$awt.events" 2>"$awt.err" 8>&- 9>&-); rc=$?
      sec=$((SECONDS - sec))
      meta=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$OCREVIEWREAD" "$awt.events" 2>/dev/null | tail -n 1)
      jq -e 'objects' <<<"$meta" >/dev/null 2>&1 || meta=$(jq -cn --arg m "$model" --arg e "$effort" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the author output could not be read"}')
      [ "$rc" != 0 ] || jq -Rrn "$OPENCODEANSWER" "$awt.events" > "$awt.answer" 2>/dev/null || rc=1
      ocpurge "$awt" ;;
    antigravity)
      s=$(agyready "$awt" readonly) || { echo "$s"; return 1; }
      (REVIEW_TIMEOUT=$HIDDEN_AUTHOR_TIMEOUT agyro "$awt" "$model" "$effort" <<<"$p" > "$awt.events" 2>"$awt.err" 8>&- 9>&-); rc=$?
      sec=$((SECONDS - sec))
      meta=$(jq -cRn --arg m "$model" --arg e "$effort" --argjson s "$sec" "$AGYREAD" "$awt.events" 2>/dev/null | tail -n 1)
      jq -e 'objects' <<<"$meta" >/dev/null 2>&1 || meta=$(jq -cn --arg m "$model" --arg e "$effort" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the author output could not be read"}')
      [ "$rc" != 0 ] || jq -Rrn "$AGYANSWER" "$awt.events" > "$awt.answer" 2>/dev/null || rc=1
      agypurge "$awt" ;;
    *) echo "unsupported CLI $agent for hidden-test author"; return 1 ;;
  esac
  meta=$(jq -c --arg a "$agent" 'del(.ok, .cause) + {cli: $a}' <<<"$meta" 2>/dev/null || printf '%s\n' "$meta")
  printf '%s\n' "$meta" > "$awt.meta"
  [ "$rc" = 0 ] || hiddenauthorerr "$awt" "$rc"
  return "$rc"
}

# Strict allowlist reader for the author's JSON response: extracts the first `{` to last `}` and accepts only
# {candidates: [{path: string, says: string, content: string}]}. Prints the candidates array on exit 0; on exit 1
# prints the refusal reason naming the offending entry.
hiddenauthorparse() { # <answer file>
  local raw obj bad
  raw=$(cat "$1" 2>/dev/null) || { echo "the author answer could not be read"; return 1; }
  obj=$(jq -Rsc 'index("{") as $s | rindex("}") as $e | if $s == null or $e == null or $s >= $e then empty else .[$s:$e + 1] | fromjson? | objects end' <<<"$raw" 2>/dev/null)
  [ -n "$obj" ] || { echo "the author answer held no valid JSON object"; return 1; }
  jq -e 'has("candidates") and (.candidates | type == "array")' <<<"$obj" >/dev/null 2>&1 \
    || { echo "the author JSON is not {candidates: [...]}"; return 1; }
  bad=$(jq -r '.candidates | to_entries[] | "candidate \(.key + 1)" as $e | .value
    | if type != "object" then "\($e) is not an object"
      elif (.path | type) != "string" then "\($e) has no path string"
      elif (.says | type) != "string" then "\($e) has no says string"
      elif (.content | type) != "string" then "\($e) has no content string"
      else empty end' <<<"$obj" | head -n 1)
  [ -z "$bad" ] || { echo "$bad"; return 1; }
  jq -c '.candidates' <<<"$obj"
}

# Submits each parsed candidate through the real `conveyor.sh hidden put`. Sets HA_SUB, HA_ACC, HA_REJ, HA_ACCPATHS,
# HA_ACCSHA, and HA_REJS without failing when individual candidates are rejected.
hiddenauthorsubmit() { # <issue> <candidates json array> <scratch dir>
  local n=$1 cands=$2 dir=$3 count i p says cand sha out rc reason
  HA_SUB=0 HA_ACC=0 HA_REJ=0 HA_ACCPATHS='[]' HA_ACCSHA='{}' HA_REJS='[]'
  count=$(jq 'length' <<<"$cands") || return 0
  for ((i = 0; i < count; i++)); do
    p=$(jq -r --argjson i "$i" '.[$i].path' <<<"$cands")
    says=$(jq -r --argjson i "$i" '.[$i].says' <<<"$cands")
    cand=$dir/cand-$i
    jq -j --argjson i "$i" '.[$i].content' <<<"$cands" > "$cand" || continue
    HA_SUB=$((HA_SUB + 1))
    out=$(CONVEYOR_MAIN=$MAIN CONVEYOR_CARDS=$CARDS bash "$HERE/conveyor.sh" hidden put "$n" "$p" "$cand" --says "$says" 2>&1); rc=$?
    if [ "$rc" = 0 ]; then
      sha=$(p_sha256 < "$cand")
      HA_ACC=$((HA_ACC + 1))
      HA_ACCPATHS=$(jq -c --arg p "$p" '. + [$p]' <<<"$HA_ACCPATHS")
      HA_ACCSHA=$(jq -c --arg p "$p" --arg h "$sha" '. + {($p): $h}' <<<"$HA_ACCSHA")
    else
      HA_REJ=$((HA_REJ + 1))
      reason=${out##*$'\n'}; reason=${reason#conveyor: hidden put: }; reason=${reason%: nothing stored}
      HA_REJS=$(jq -c --arg p "$p" --arg r "${reason:0:300}" '. + [{path: $p, reason: $r}]' <<<"$HA_REJS")
    fi
    rm -f "$cand"
  done
}

# Writes the pilot yield artifact atomically to $ST/kept/<card>/<card>.hiddenauthor.json (survives `hidden drop`),
# computing incremental cost via stepsusd (lib/records.sh) when usage metadata includes a model and usage object,
# and records a `hiddenauthor` step line so card, issue and day dollar limits count the author's spend.
hiddenauthorwrite() { # <card> <issue> <base sha> <status> <reason>
  local c=$1 n=$2 sha=$3 st=$4 why=$5 d=$ST/kept/$1 tmp rec cost=null meta=${HA_META:-} ah=${HA_ACCSHA:-}
  [ -n "$meta" ] || meta='{}'
  [ -n "$ah" ] || ah='{}'
  if jq -e '(.model | type == "string" and . != "") and (.usage | type == "object")' <<<"$meta" >/dev/null 2>&1; then
    cost=$(jq -cn --argjson u "$meta" '[{step: "build"} + $u]' | stepsusd 2>/dev/null) || cost=null
    [ -n "$cost" ] || cost=null
  fi
  if mkdir -p "$d" && tmp=$(mktemp "$d/.hiddenauthor.XXXXXX"); then
    jq -cn --arg c "$c" --argjson n "$n" --arg sha "$sha" --arg st "$st" --arg why "$why" \
      --argjson sub "${HA_SUB:-0}" --argjson acc "${HA_ACC:-0}" --argjson rej "${HA_REJ:-0}" \
      --argjson ap "${HA_ACCPATHS:-[]}" --argjson ah "$ah" --argjson rj "${HA_REJS:-[]}" \
      --argjson cost "$cost" --argjson meta "$meta" \
      '{card: $c, issue: $n, baseSha: $sha, status: $st, submitted: $sub, accepted: $acc, rejected: $rej,
        acceptedPaths: $ap, acceptedSha256: $ah, rejections: $rj, defectsCaught: 0, caughtPaths: [],
        falsePositives: null, falsePositivePaths: [], costUsd: $cost}
        + (if $why == "" then {} else {reason: $why} end)
        + ($meta | with_entries(select(.key | IN("model", "effort", "cli", "sec", "tokens", "usage", "unread"))))' > "$tmp" \
      && mv -f "$tmp" "$d/$c.hiddenauthor.json" || { rm -f "$tmp"; echo "conveyor: card $c: could not write hidden-test author artifact in $d" >&2; }
  else
    echo "conveyor: card $c: could not write hidden-test author artifact in $d" >&2
  fi
  rec=$(jq -cn --arg why "$why" --argjson meta "$meta" \
    '(if $why == "" then {} else {reason: $why} end)
     + ($meta | with_entries(select((.key | IN("model", "effort", "cli", "sec", "tokens", "usage", "unread")) and .value != null and (.key != "tokens" or (.value | type) == "object"))))')
  record "$c" "$n" hiddenauthor "$st" "$rec"
  echo "conveyor: card $c: hidden-test author ($st): submitted ${HA_SUB:-0}, accepted ${HA_ACC:-0}, rejected ${HA_REJ:-0}, cost $cost"
}

# Entry point from cardbuild() (lib/card.sh). Runs one independent pre-build author agent on baseline main, submits
# candidates via `hidden put`, records pilot yield, cleans up its temporary worktree, and always returns 0.
hiddenauthor() { # <card> <issue number> <worktree> <issue json>
  local c=$1 n=$2 wt=$3 issue=$4 cc sha awt prompt cands status=ok why='' err
  local HA_META='{}' HA_SUB=0 HA_ACC=0 HA_REJ=0 HA_ACCPATHS='[]' HA_ACCSHA='{}' HA_REJS='[]'
  cc=${CARDCTL:-}; [ -n "$cc" ] || cc=$(ctl 2>/dev/null) || cc=''
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || { hiddenauthorwrite "$c" "$n" "" failed "$BRANCH has no commit"; return 0; }
  if ! err=$(usdstop "$wt"); then
    hiddenauthorwrite "$c" "$n" "$sha" skipped "${err:0:300}"
    return 0
  fi
  awt=$CARDS/hiddenauthor/$c.$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  pushgatelive "$wt" "running hidden-test author" build
  if ! mkdir -p "${awt%/*}" || ! err=$(git -C "$MAIN" worktree add -q --detach "$awt" "$sha" 2>&1 < /dev/null); then
    tadrop "$awt"; rm -rf "$awt".*; rm -f "$wt.live" "$wt.live.tmp"
    hiddenauthorwrite "$c" "$n" "$sha" failed "could not create baseline worktree: ${err:0:200}"
    return 0
  fi
  if ! prompt=$(hiddenauthorprompt "$issue" "$sha"); then
    status=failed why="could not build author prompt"
  elif ! err=$(hiddenauthorcall "$awt" "$prompt" "$cc"); then
    [ ! -s "$awt.meta" ] || HA_META=$(cat "$awt.meta" 2>/dev/null) || HA_META='{}'
    status=failed why="author call failed: ${err:0:240}"
  else
    [ ! -s "$awt.meta" ] || HA_META=$(cat "$awt.meta" 2>/dev/null) || HA_META='{}'
    if ! cands=$(hiddenauthorparse "$awt.answer"); then
      status=invalid why="${cands:0:240}"
    elif [ "$(jq 'length' <<<"$cands")" = 0 ]; then
      status=empty why="author returned no candidate tests"
    else
      pushgatelive "$wt" "submitting hidden-test candidates" build
      hiddenauthorsubmit "$n" "$cands" "$awt"
    fi
  fi
  tadrop "$awt"; rm -rf "$awt".*; rm -f "$wt.live" "$wt.live.tmp"
  hiddenauthorwrite "$c" "$n" "$sha" "$status" "$why"
  return 0
}
